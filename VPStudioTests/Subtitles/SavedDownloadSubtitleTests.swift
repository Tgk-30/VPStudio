import Foundation
import GRDB
import SwiftUI
import Testing
@testable import VPStudio

@Suite struct SavedDownloadSubtitleTests {
    #if !VPSTUDIO_REMEMBERED_CAPTION_BASELINE
    @Test @MainActor func rememberedCaptionReopensOnlyTheExactCopyUsingPersistedChoices() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appendingPathComponent("remember.sqlite").path
        let download = download(root, episode: "fixture-s02e03")
        let owner = try scope(download)
        let other = try scope(self.download(root, episode: download.episodeId))
        let otherEpisode = try scope(download, episode: "fixture-s02e04")
        var replacedCopy = download
        replacedCopy.fileName = "Replacement cut.mkv"
        let changedFingerprint = try scope(replacedCopy)
        let original = try fixture(root)
        let choice = SavedDownloadSubtitle.RememberedChoice(scope: owner, entry: .init(subtitle: original.subtitle))
        let titleKey = try #require(PlayerTitlePreferences.storageKey(mediaID: download.mediaId, episodeID: download.episodeId))
        do {
            let database = try DatabaseManager(path: path)
            try await database.migrate()
            try await database.saveDownloadTask(download)
            try await database.saveDownloadSubtitle(original, in: owner, replacing: nil)
            let settings = SettingsManager(database: database, secretStore: TestSecretStore())
            let stored = PlayerTitlePreferences(rememberedDownloadSubtitle: choice)
            let payload = try #require(stored.encoded)
            #expect(!payload.contains(root.path) && !payload.contains(download.id)
                && !payload.contains(download.episodeId ?? "") && !payload.contains(original.subtitle.fileName))
            try await settings.savePlayerTitlePreferences(stored, forKey: titleKey)
        }
        let database = try DatabaseManager(path: path)
        let settings = SettingsManager(database: database, secretStore: TestSecretStore())
        let preferences = try await PlayerTitlePreferenceLoader.Snapshot.read(key: titleKey, settings: settings).preferences
        let restored = try #require(preferences.rememberedDownloadSubtitle)
        #expect(restored == choice)
        let caption = try await restored.prepare(in: owner, episodeClock: nil, stillCurrent: { true }, read: {
            try await database.readSavedDownloadSubtitle(in: owner, expectedID: restored.subtitleID)
        })
        #expect(caption.timeline.frame(at: 4.2)?.text == nil)
        #expect(caption.timeline.frame(at: 4.3)?.text == "Saved line")
        for wrong in [other, otherEpisode, changedFingerprint] {
            await #expect(throws: CancellationError.self) {
                try await restored.prepare(in: wrong, episodeClock: nil, stillCurrent: { true }, read: {
                    Issue.record("A different copy/episode must not read the saved subtitle")
                    throw SavedDownloadSubtitle.Failure.unavailable
                })
            }
        }
        let replacement = try fixture(root, name: "New.en.srt", caption: "Another subtitle")
        try await database.saveDownloadSubtitle(replacement, in: owner, replacing: restored.subtitleID)
        await #expect(throws: SavedDownloadSubtitle.Failure.self) {
            try await restored.prepare(in: owner, episodeClock: nil, stillCurrent: { true }, read: {
                try await database.readSavedDownloadSubtitle(in: owner, expectedID: restored.subtitleID)
            })
        }
        #expect(try await database.savedDownloadSubtitle(in: owner)?.subtitle.id == replacement.subtitle.id)
    }

    @Test @MainActor func rememberedCaptionRespectsOffNewChoicesAndVerifiedEpisodeClocks() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let copy = combinedDownload(root)
        let clock = try combinedSubtitleClock()
        let owner = try verifiedScope(copy, clock: clock)
        let unproved = try scope(copy, episode: clock.episodeID)
        let authored = try fixture(root)
        let prepared = try authored.usingLocalFileTiming(.episode, episodeClock: clock)
        let entry = SavedDownloadSubtitle(subtitle: prepared.subtitle, timing: .episode)
        let choice = SavedDownloadSubtitle.RememberedChoice(scope: owner, entry: entry)
        #expect(choice.matches(unproved) && !choice.canRead(in: unproved, episodeClock: nil))
        #expect(choice.canRead(in: owner, episodeClock: clock))
        #expect(!choice.canRead(in: owner, episodeClock: try combinedSubtitleClock(episode: 5)))
        let file = SavedDownloadSubtitle.File(entry: entry, body: try #require(authored.localFileBody), episodeID: clock.episodeID)
        let aligned = try await choice.prepare(in: owner, episodeClock: clock, stillCurrent: { true }, read: { file })
        #expect(aligned.timeline.frame(at: 4.5)?.text == nil && aligned.timeline.frame(at: 99.6)?.text == "Saved line")

        let saved = PlayerTitlePreferences(playbackRate: 1.5, subtitlesOff: false, rememberedDownloadSubtitle: choice)
        let off = PlayerTitlePreferences(subtitlesOff: true)
        let french = PlayerTitlePreferences(subtitlesOff: false, subtitle: .init(name: "French", language: "fr"))
        #expect(saved.forEpisodeContinuation == PlayerTitlePreferences(playbackRate: 1.5))
        #expect(saved.merging(.init(playbackRate: 2)).rememberedDownloadSubtitle == choice)
        #expect(off.merging(saved).rememberedDownloadSubtitle == choice)
        #expect(PlayerTitlePreferenceLoader.resolved(saved: saved, inherited: french, live: .empty,
                                                    preservesLive: false).rememberedDownloadSubtitle == choice)
        let live = PlayerTitlePreferenceLoader.resolved(saved: saved, inherited: .empty, live: french, preservesLive: true)
        #expect(live.rememberedDownloadSubtitle == nil && live.subtitle?.language == "fr")
        #expect(saved.merging(off).rememberedDownloadSubtitle == nil && saved.merging(off).subtitlesOff == true)
        let older = PlayerTitlePreferences.decode(#"{"subtitlesOff":true}"#)
        #expect(older.subtitlesOff == true && older.rememberedDownloadSubtitle == nil)
    }

    @Test @MainActor func pendingRememberedCaptionCannotPublishAfterTheViewerChangesChoice() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let owner = try scope(download(root))
        let authored = try fixture(root)
        let entry = SavedDownloadSubtitle(subtitle: authored.subtitle)
        let choice = SavedDownloadSubtitle.RememberedChoice(scope: owner, entry: entry)
        let file = SavedDownloadSubtitle.File(entry: entry, body: try #require(authored.localFileBody), episodeID: nil)
        var current = true
        var held: CheckedContinuation<SavedDownloadSubtitle.File, Never>?
        let (reads, signal) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let task = Task {
            try await choice.prepare(in: owner, episodeClock: nil, stillCurrent: { current }, read: {
                await withCheckedContinuation { reply in
                    held = reply
                    signal.yield(())
                    signal.finish()
                }
            })
        }
        var iterator = reads.makeAsyncIterator()
        _ = await iterator.next()
        current = false
        try #require(held).resume(returning: file)
        await #expect(throws: CancellationError.self) { try await task.value }
    }
    #endif

    @Test func savedSubtitleRequiresExplicitReopenChoiceAndUsesTheCurrentWindow() throws {
        let repo = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: repo.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        let text = try String(contentsOf: repo.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerSubtitleFileImportSection.swift"), encoding: .utf8)
        #expect(text.contains("Use & Remember") && source.contains(".task(id: savedCaption)") &&
            source.contains("stillCurrent: { savedDownloadSubtitleRestore == request }") &&
            source.contains("subtitleSelectionMode == .automaticPreferred, subtitleFileImportRequest == nil"))
    }

    #if os(visionOS)
    @Test @MainActor func rendersRememberedCaptionBeforeAndAfterAtBothTextSizes() throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let entry = SavedDownloadSubtitle(subtitle: try fixture(root, name: "Episode 4 — English.en.srt").subtitle)
        let directory = ProcessInfo.processInfo.environment["VPSTUDIO_REMEMBERED_CAPTION_RENDER"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
        var actions = 0
        for (size, width, label) in [(DynamicTypeSize.large, CGFloat(435), "regular"), (.accessibility5, 380, "largest")] {
            for remembered in [false, true] {
                var row = SavedDownloadSubtitleActions(entry: entry, canChoose: true,
                    addAndSave: { actions += 1 }, use: { actions += 1 }, forget: { actions += 1 },
                    episode: EpisodePlaybackCoordinate(season: 2, episode: 4))
                #if !VPSTUDIO_REMEMBERED_CAPTION_BASELINE
                row.remember = { actions += 1 }
                row.isRemembered = remembered
                #endif
                let view = VStack(alignment: .leading, spacing: 10) { row.buttonStyle(.plain) }
                    .padding(20).frame(width: width, alignment: .leading).background(Color.black)
                    .environment(\.dynamicTypeSize, size).environment(\.colorScheme, .dark)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                let image = try #require(renderer.uiImage)
                #expect(image.cgImage?.width == Int(width * 2))
                if let directory {
                    try #require(image.pngData()).write(to: directory.appendingPathComponent("\(label)-\(remembered ? "remembered" : "offer").png"))
                }
            }
        }
        #expect(actions == 0)
    }
    #endif

    @Test func aSavedJapaneseCaptionKeepsItsDecodedTextAndRoleAfterReopen() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let dbPath = root.appendingPathComponent("subtitle.sqlite").path
        let file = root.appendingPathComponent("Fixture.ja.SDH.srt")
        let dialogue = try #require(Data(base64Encoded: "jp+CzI/qlsqCxYLcgr2J74KigtyCtYLlgqSBQg=="))
        let body = Data("1\n00:00:01,000 --> 00:00:03,000\n".utf8) + dialogue + Data("\n".utf8)
        try body.write(to: file)
        let prepared = try PreparedExternalSubtitle.loadLocalFile(file, keepBody: true)
        let copy = download(root)
        let owner = try scope(copy)
        do {
            let db = try DatabaseManager(path: dbPath)
            try await db.migrate()
            try await db.saveDownloadTask(copy)
            try await db.saveDownloadSubtitle(prepared, in: owner, replacing: nil)
        }

        let reopened = try DatabaseManager(path: dbPath)
        let saved = try await reopened.readSavedDownloadSubtitle(in: owner, expectedID: prepared.subtitle.id)
        #expect(saved.body == body && saved.entry.subtitle.language == "ja")
        let decoded = try await saved.prepare()
        let track = PlayerSubtitlePolicy.catalogTrackPreference(for: decoded.subtitle)
        #expect(track.language == "ja" && track.role == .sdh)
        #expect(decoded.timeline.frame(at: 2)?.text == "次の場面でまた会いましょう。")
        #expect(decoded.timeline.frame(at: 3)?.text == nil)
        #expect(try Data(contentsOf: file) == body)
    }

    private func combinedDownload(_ root: URL) -> DownloadTask {
        var copy = download(root, episode: "fixture-s02e03")
        copy.fileName = "Fixture.S02E03-E05.mkv"
        copy.seasonNumber = 2
        copy.episodeNumber = 3
        return copy
    }

    @Test func oneCombinedDownloadCanKeepTwoIndependentSavedSubtitles() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appendingPathComponent("combined.sqlite").path
        let copy = combinedDownload(root)
        let first = try scope(copy)
        let e3 = try fixture(root, name: "Third.en.srt", caption: "Third episode")
        let e4 = try fixture(root, name: "Fourth.fr.srt", caption: "Fourth episode")
        #if VPSTUDIO_SAVED_SUBTITLE_EPISODES_BASELINE
        let second = try scope(copy, episode: "fixture-s02e04")
        #else
        let clock = try combinedSubtitleClock()
        let second = try verifiedScope(copy, clock: clock)
        #endif
        do {
            let db = try DatabaseManager(path: path)
            try await db.migrate()
            try await db.saveDownloadTask(copy)
            try await db.saveDownloadSubtitle(e3, in: first, replacing: nil)
            #if VPSTUDIO_SAVED_SUBTITLE_EPISODES_BASELINE
            await #expect(throws: Never.self) {
                try await db.saveDownloadSubtitle(e4, in: second, replacing: nil)
            }
            #else
            let episodeTimed = try e4.usingLocalFileTiming(.episode, episodeClock: clock)
            try await db.saveDownloadSubtitle(episodeTimed, in: second, replacing: nil)
            #endif
        }
        let reopened = try DatabaseManager(path: path)
        try await reopened.migrate()
        #expect(try await reopened.savedDownloadSubtitle(in: first)?.subtitle == e3.subtitle)
        #expect(try await reopened.savedDownloadSubtitle(in: second)?.subtitle == e4.subtitle)
        #if !VPSTUDIO_SAVED_SUBTITLE_EPISODES_BASELINE
        let loaded = try await reopened.readSavedDownloadSubtitle(in: second, expectedID: e4.subtitle.id)
        #expect(loaded.entry.timing == .episode && loaded.body == e4.localFileBody)
        #expect(try await loaded.prepare(episodeClock: clock).timeline.frame(at: 99.5)?.text == "Fourth episode")
        let replacement = try fixture(root, name: "Fourth2.en.srt", caption: "Replacement")
        await #expect(throws: SavedDownloadSubtitle.Failure.self) {
            try await reopened.saveDownloadSubtitle(replacement, in: second, replacing: e3.subtitle.id)
        }
        try await reopened.saveDownloadSubtitle(replacement, in: second, replacing: e4.subtitle.id)
        #expect(try await reopened.savedDownloadSubtitle(in: first)?.subtitle == e3.subtitle)
        #expect(try await reopened.savedDownloadSubtitle(in: second)?.subtitle == replacement.subtitle)
        try await reopened.forgetDownloadSubtitle(in: second, expectedID: replacement.subtitle.id)
        #expect(try await reopened.savedDownloadSubtitle(in: first)?.subtitle == e3.subtitle)
        #expect(try await reopened.savedDownloadSubtitle(in: second) == nil)
        #expect(try Data(contentsOf: root.appendingPathComponent("Fourth.fr.srt")) == e4.localFileBody)
        #endif
    }

    #if !VPSTUDIO_SAVED_SUBTITLE_EPISODES_BASELINE
    private func combinedSubtitleClock(episode: Int = 4, id: String = "fixture-s02e04") throws -> LocalSubtitleEpisodeClock {
        let coordinate = try #require(EpisodePlaybackCoordinate(season: 2, episode: episode))
        return try #require(LocalSubtitleEpisodeClock(scope: PlayerChapterBrowserScope.resolve(
            episodeID: id, coordinate: coordinate, fileName: "Fixture.S02E03-E05.mkv", chapters: [
                .init(id: 1, title: "S02E03", startTime: 0, endTime: 95.25),
                .init(id: 2, title: "S02E04", startTime: 95.25, endTime: 155.5),
                .init(id: 3, title: "S02E05", startTime: 155.5, endTime: 183)
            ], duration: 183)))
    }

    private func verifiedScope(_ copy: DownloadTask, clock: LocalSubtitleEpisodeClock,
                               id: String? = nil) throws -> SavedDownloadSubtitleScope {
        let stream = try #require(DownloadPlaybackPolicy.sessionRequest(for: copy)?.stream)
        return try #require(SavedDownloadSubtitleScope(stream: stream, episodeID: id ?? clock.episodeID, combinedEpisode: clock))
    }

    @Test func aNeighborCannotUseTheSameDownloadWithoutTheMatchingChapterProof() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let copy = combinedDownload(root)
        try await db.saveDownloadTask(copy)
        let withProof = try verifiedScope(copy, clock: combinedSubtitleClock())
        let raw = try fixture(root)
        try await db.saveDownloadSubtitle(raw, in: withProof, replacing: nil)
        let conflictingClock = try combinedSubtitleClock(episode: 5, id: "fixture-s02e04")
        for unproved in [try scope(copy, episode: "fixture-s02e04"), try verifiedScope(copy, clock: conflictingClock),
                         try verifiedScope(copy, clock: combinedSubtitleClock(), id: "fixture-s02e05")] {
            #expect(unproved.combinedEpisode == nil)
            await #expect(throws: SavedDownloadSubtitle.Failure.self) {
                try await db.readSavedDownloadSubtitle(in: unproved, expectedID: raw.subtitle.id)
            }
        }
        var changed = copy
        changed.fileName = "Different.S02E03-E04.mkv"
        try await db.saveDownloadTask(changed)
        await #expect(throws: SavedDownloadSubtitle.Failure.self) {
            try await db.savedDownloadSubtitle(in: withProof)
        }
    }

    @Test func v29KeepsAnExistingEpisodeTimedSubtitleWhenAddingTheNextEpisode() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appendingPathComponent("v29.sqlite").path
        let copy = combinedDownload(root)
        let e3 = try combinedSubtitleClock(episode: 3, id: "fixture-s02e03")
        let first = try verifiedScope(copy, clock: e3)
        let second = try verifiedScope(copy, clock: combinedSubtitleClock())
        let raw = try fixture(root)
        let aligned = try raw.usingLocalFileTiming(.episode, episodeClock: e3)
        do {
            let db = try DatabaseManager(path: path)
            try await db.migrate()
            try await db.saveDownloadTask(copy)
            try await db.saveDownloadSubtitle(aligned, in: first, replacing: nil)
        }
        try await restoreLegacySubtitleSchema(at: path, keepsTiming: true)
        let db = try DatabaseManager(path: path)
        try await db.migrate()
        let migrated = try await db.readSavedDownloadSubtitle(in: first, expectedID: raw.subtitle.id)
        #expect(migrated.entry.timing == .episode && migrated.body == raw.localFileBody)
        let other = try fixture(root, name: "Second.srt", caption: "A separate file")
        try await db.saveDownloadSubtitle(other, in: second, replacing: nil)
        #expect(try await db.savedDownloadSubtitle(in: first)?.subtitle == raw.subtitle)
        #expect(try await db.savedDownloadSubtitle(in: second)?.subtitle == other.subtitle)
        try await db.deleteDownloadTask(id: copy.id)
        try await db.saveDownloadTask(copy)
        #expect(try await db.savedDownloadSubtitle(in: first) == nil)
        #expect(try await db.savedDownloadSubtitle(in: second) == nil)
    }

    @Test func storageLimitStillCountsOtherEpisodesOnTheSameDownload() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let copy = combinedDownload(root)
        let first = try scope(copy)
        let second = try verifiedScope(copy, clock: combinedSubtitleClock())
        let prepared = try fixture(root)
        try await database.saveDownloadTask(copy)
        try await database.saveDownloadSubtitle(prepared, in: first, replacing: nil)
        try await database.writeInTransaction { db in
            try db.execute(sql: "UPDATE saved_download_subtitles SET body = zeroblob(?) WHERE downloadID = ?",
                           arguments: [24 * 1024 * 1024, copy.id])
        }
        await #expect(throws: SavedDownloadSubtitle.Failure.self) {
            try await database.saveDownloadSubtitle(prepared, in: second, replacing: nil)
        }
        #expect(try await database.savedDownloadSubtitle(in: second) == nil)
        try await database.saveDownloadSubtitle(prepared, in: first, replacing: prepared.subtitle.id)
        try await database.saveDownloadSubtitle(prepared, in: second, replacing: nil)
        #expect(try await database.savedDownloadSubtitle(in: second)?.subtitle == prepared.subtitle)
    }

    private func restoreLegacySubtitleSchema(at path: String, keepsTiming: Bool) async throws {
        let database = try DatabaseQueue(path: path)
        try await database.write { db in
            try db.execute(sql: """
                CREATE TABLE legacy_subtitles (
                    downloadID TEXT PRIMARY KEY REFERENCES download_tasks(id) ON DELETE CASCADE,
                    fingerprint TEXT NOT NULL, episodeID TEXT, subtitleID TEXT NOT NULL,
                    fileName TEXT NOT NULL, language TEXT NOT NULL, format TEXT NOT NULL, body BLOB NOT NULL
                    \(keepsTiming ? ", timing TEXT NOT NULL DEFAULT 'fullVideo'" : "")
                )
                """)
            try db.execute(sql: """
                INSERT INTO legacy_subtitles
                SELECT downloadID, fingerprint, NULLIF(episodeID, ''), subtitleID, fileName, language, format, body
                    \(keepsTiming ? ", timing" : "")
                FROM saved_download_subtitles
                """)
            try db.drop(table: "saved_download_subtitles")
            try db.rename(table: "legacy_subtitles", to: "saved_download_subtitles")
            try db.execute(sql: "DELETE FROM grdb_migrations WHERE identifier = 'v30_saved_subtitles_per_episode'")
            if !keepsTiming {
                try db.execute(sql: "DELETE FROM grdb_migrations WHERE identifier = 'v29_saved_subtitle_timing'")
            }
        }
    }
    #endif

    @Test @MainActor func localEpisodeFileStartsAtTheVerifiedChapterWithoutChangingTheOriginal() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let raw = try fixture(root)
        let url = root.appendingPathComponent("Dialogue.en.srt")
        let original = try Data(contentsOf: url)
        #if VPSTUDIO_LOCAL_EPISODE_SUBTITLE_BASELINE
        let prepared = try await ExternalSubtitleFileImportTransaction.prepareFile(url, keepBody: true)
        #else
        let coordinate = try #require(EpisodePlaybackCoordinate(season: 2, episode: 4))
        let clock = try #require(LocalSubtitleEpisodeClock(scope: PlayerChapterBrowserScope.resolve(
            episodeID: "tt1000345:2:4", coordinate: coordinate, fileName: "Fixture.S02E03-E05.mkv",
            chapters: [.init(id: 1, title: "S02E03", startTime: 0, endTime: 95.25),
                       .init(id: 2, title: "S02E04", startTime: 95.25, endTime: 155.5),
                       .init(id: 3, title: "S02E05", startTime: 155.5, endTime: 183)], duration: 183)))
        #expect(clock.interval == 95.25..<155.5)
        let prepared = try await ExternalSubtitleFileImportTransaction.prepareFile(url, keepBody: true,
            timing: .episode, episodeClock: clock)
        #expect(prepared.localEpisodeClock == clock)
        #expect(prepared.localFileTiming == .episode && prepared.localFileBody == original)
        #expect(prepared.timeline.styles == raw.timeline.styles)
        #endif
        #expect(prepared.timeline.frame(at: 4.5)?.text == nil)
        #expect(prepared.timeline.frame(at: 99.5)?.text == "Saved line")
        #expect(prepared.timeline.frame(at: 102)?.text == nil)
        #expect(try Data(contentsOf: url) == original && raw.timeline.frame(at: 4.5)?.text == "Saved line")
    }

    #if !VPSTUDIO_LOCAL_EPISODE_SUBTITLE_BASELINE
    private func episodeClock(id: String = "tt1000345:2:4", start: TimeInterval = 95.25,
                              end: TimeInterval = 155.5) throws -> LocalSubtitleEpisodeClock {
        let coordinate = try #require(EpisodePlaybackCoordinate(season: 2, episode: 4))
        return try #require(LocalSubtitleEpisodeClock(scope: .episode(id: id, coordinate: coordinate, interval: start..<end)))
    }

    @Test func episodeTimingFailsWithoutABoundaryOrIfTheFileExtendsPastIt() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("Too-long.en.srt")
        let data = Data("1\n00:00:04,250 --> 00:01:00,251\nLate line\n".utf8)
        try data.write(to: url)
        let clock = try episodeClock()
        await #expect(throws: ExternalSubtitlePreparationError.episodeTimingDoesNotFit) {
            try await ExternalSubtitleFileImportTransaction.prepareFile(url, timing: .episode, episodeClock: clock)
        }
        await #expect(throws: ExternalSubtitlePreparationError.episodeClockChanged) {
            try await ExternalSubtitleFileImportTransaction.prepareFile(url, timing: .episode)
        }
        let whole = try await ExternalSubtitleFileImportTransaction.prepareFile(url, timing: .fullVideo, episodeClock: clock)
        #expect(whole.localEpisodeClock == nil && whole.timeline.frame(at: 20)?.text == "Late line")
        let exactEnd = Data("1\n00:00:04,250 --> 00:01:00,250\nLast line\n".utf8)
        try exactEnd.write(to: url)
        let exact = try await ExternalSubtitleFileImportTransaction.prepareFile(url, timing: .episode, episodeClock: clock)
        #expect(exact.timeline.frame(at: 155.499)?.text == "Last line")
        #expect(exact.timeline.frame(at: 155.5)?.text == nil)
        let first = try episodeClock(start: 0, end: 80)
        let anchoredAtZero = try await ExternalSubtitleFileImportTransaction.prepareFile(url, timing: .episode, episodeClock: first)
        #expect(anchoredAtZero.localEpisodeClock == first && anchoredAtZero.timeline.frame(at: 4.25)?.text == "Last line")
    }

    @Test @MainActor func changedChapterProofRetiresOnlyEpisodeTimedLoadedTracks() throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let raw = try fixture(root)
        let clock = try episodeClock()
        let prepared = try raw.usingLocalFileTiming(.episode, episodeClock: clock)
        let engine = VPPlayerEngine()
        let ordinary = try engine.addPreparedExternalSubtitle(raw, key: raw.localFileTrackKey)
        let relative = try engine.addPreparedExternalSubtitle(prepared, key: prepared.localFileTrackKey)
        #expect(ordinary != relative && engine.isLocalFileSubtitleTrack(relative))
        #expect(engine.localEpisodeClock(forSubtitleTrack: relative) == clock)
        engine.selectSubtitleTrack(relative)
        engine.removeLoadedSubtitlesWithChangedEpisodeClock(clock)
        #expect(engine.selectedSubtitleTrack == relative)
        engine.removeLoadedSubtitlesWithChangedEpisodeClock(try episodeClock(start: 100))
        #expect(engine.loadedSubtitleTrackID(for: prepared.localFileTrackKey) == nil)
        #expect(engine.selectedSubtitleTrack == -1 && engine.loadedSubtitleTrackID(for: raw.localFileTrackKey) == ordinary)
    }

    @Test func savedEpisodeTimingReopensRawBytesOnlyAgainstTheSameEpisode() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appendingPathComponent("saved.sqlite").path
        let row = download(root, episode: "tt1000345:2:4")
        let target = try scope(row)
        let raw = try fixture(root)
        let clock = try episodeClock()
        let prepared = try raw.usingLocalFileTiming(.episode, episodeClock: clock)
        do {
            let db = try DatabaseManager(path: path)
            try await db.migrate()
            try await db.saveDownloadTask(row)
            let other = try raw.usingLocalFileTiming(.episode, episodeClock: episodeClock(id: "tt1000345:2:5"))
            await #expect(throws: SavedDownloadSubtitle.Failure.self) {
                try await db.saveDownloadSubtitle(other, in: target, replacing: nil)
            }
            try await db.saveDownloadSubtitle(prepared, in: target, replacing: nil)
        }
        let reopened = try DatabaseManager(path: path)
        try await reopened.migrate()
        let entry = try #require(try await reopened.savedDownloadSubtitle(in: target))
        #expect(entry.timing == .episode && entry.subtitle == raw.subtitle)
        let stored = try await reopened.readSavedDownloadSubtitle(in: target, expectedID: entry.subtitle.id)
        #expect(stored.body == raw.localFileBody)
        await #expect(throws: ExternalSubtitlePreparationError.episodeClockChanged) { try await stored.prepare() }
        let wrong = try episodeClock(id: "tt1000345:2:5")
        await #expect(throws: ExternalSubtitlePreparationError.episodeClockChanged) { try await stored.prepare(episodeClock: wrong) }
        let newChapter = try episodeClock(start: 100)
        let restored = try await stored.prepare(episodeClock: newChapter)
        #expect(restored.timeline.frame(at: 99.5)?.text == nil && restored.timeline.frame(at: 104.25)?.text == "Saved line")
        #expect(restored.timeline.styles == raw.timeline.styles)
    }

    @Test func legacySavedRowsMigrateWithoutMovingTheirCues() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appendingPathComponent("legacy.sqlite").path
        let row = download(root)
        let target = try scope(row)
        let raw = try fixture(root)
        do {
            let db = try DatabaseManager(path: path)
            try await db.migrate()
            try await db.saveDownloadTask(row)
            try await db.saveDownloadSubtitle(raw, in: target, replacing: nil)
            try await db.setSetting(key: "legacy-keep", value: "unchanged")
        }
        #if VPSTUDIO_SAVED_SUBTITLE_EPISODES_BASELINE
        do {
            let database = try DatabaseQueue(path: path)
            try await database.write { db in
                try db.execute(sql: "ALTER TABLE saved_download_subtitles DROP COLUMN timing")
                try db.execute(sql: "DELETE FROM grdb_migrations WHERE identifier = 'v29_saved_subtitle_timing'")
            }
        }
        #else
        try await restoreLegacySubtitleSchema(at: path, keepsTiming: false)
        #endif
        let migrated = try DatabaseManager(path: path)
        try await migrated.migrate()
        let stored = try await migrated.readSavedDownloadSubtitle(in: target, expectedID: raw.subtitle.id)
        #expect(stored.entry.timing == .fullVideo && stored.body == raw.localFileBody)
        let restored = try await stored.prepare()
        #expect(restored.timeline.frame(at: 4.25)?.text == "Saved line")
        #expect(try await migrated.getSetting(key: "legacy-keep") == "unchanged")
    }

    #if os(visionOS)
    #if !VPSTUDIO_SAVED_SUBTITLE_EPISODES_BASELINE
    @Test @MainActor func rendersTheSelectedEpisodesSavedSubtitleActions() throws {
        let output = ProcessInfo.processInfo.environment["VPSTUDIO_SAVED_EPISODE_SCOPE_RENDER"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
        let clock = try combinedSubtitleClock()
        let entry = SavedDownloadSubtitle(subtitle: Subtitle(id: "episode-four", language: "fr",
            fileName: "Fourth Episode.fr.srt", url: "", format: .srt), timing: .episode)
        var calls = 0
        for (size, width, suffix) in [(DynamicTypeSize.large, CGFloat(440), "standard"), (.accessibility5, 340, "largest")] {
            for saved in [false, true] {
                let view = VStack(alignment: .leading, spacing: VPSpace.tight) {
                    SavedDownloadSubtitleActions(entry: saved ? entry : nil, canChoose: true,
                        addAndSave: { calls += 1 }, use: { calls += 1 }, forget: { calls += 1 }, episode: clock.coordinate)
                }
                .padding(20).frame(width: width, alignment: .leading)
                .foregroundStyle(Color.white).background(Color.black)
                .environment(\.dynamicTypeSize, size).environment(\.colorScheme, .dark)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                let rendered = try #require(renderer.uiImage)
                #expect(rendered.size.width == width && rendered.size.height > 80)
                if let output {
                    try #require(rendered.pngData()).write(to: output.appendingPathComponent(
                        "\(saved ? "saved" : "empty")-\(suffix).png"))
                }
            }
        }
        #expect(calls == 0)
    }
    #endif

    @Test @MainActor func rendersSubtitleFileTimingAtBothTextSizes() throws {
        let directory = ProcessInfo.processInfo.environment["VPSTUDIO_LOCAL_CAPTION_TIMING_RENDER"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
        let clock = try episodeClock()
        var calls = 0
        for (size, width, name) in [(DynamicTypeSize.large, CGFloat(440), "standard"), (.accessibility5, 340, "largest")] {
            let view = PlayerSubtitleFileTimingOptions(clock: clock, selection: .episode, canChoose: true) { _ in calls += 1 }
                .padding(20).frame(width: width, alignment: .leading)
                .foregroundStyle(Color.white).background(Color.black)
                .environment(\.dynamicTypeSize, size).environment(\.colorScheme, .dark)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            let rendered = try #require(renderer.uiImage)
            #expect(rendered.size.width == width && rendered.size.height > 75)
            if let directory { try #require(rendered.pngData()).write(to: directory.appendingPathComponent("\(name).png")) }
        }
        #expect(calls == 0)
    }
    #endif
    #endif

    private func scratch() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func download(_ root: URL, episode: String? = nil, id: String = UUID().uuidString) -> DownloadTask {
        DownloadTask(id: id, mediaId: episode == nil ? "tt1000123" : "tt1000345", episodeId: episode,
            fileName: "Local copy.mkv", status: .completed, bytesWritten: 20, totalBytes: 20,
            destinationPath: root.appendingPathComponent("Local copy.mkv").path,
            mediaType: episode == nil ? "movie" : "series")
    }

    private func scope(_ task: DownloadTask, episode: String? = nil) throws -> SavedDownloadSubtitleScope {
        let stream = try #require(DownloadPlaybackPolicy.sessionRequest(for: task)?.stream)
        return try #require(SavedDownloadSubtitleScope(stream: stream, episodeID: episode ?? task.episodeId))
    }

    private func fixture(_ root: URL, name: String = "Dialogue.en.srt",
                         caption: String = "<i>Saved line</i>", keep: Bool = true) throws -> PreparedExternalSubtitle {
        let url = root.appendingPathComponent(name)
        try "1\n00:00:04,250 --> 00:00:06,750\n\(caption)\n".write(to: url, atomically: true, encoding: .utf8)
        return try PreparedExternalSubtitle.loadLocalFile(url, keepBody: keep)
    }

    @Test func migratesAndReopensTheExactOfflineCopyWithOriginalTimingAndStyle() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appendingPathComponent("before.sqlite").path
        let download = download(root)
        let target = try scope(download)
        let prepared = try fixture(root)
        let original = root.appendingPathComponent("Dialogue.en.srt")
        let originalBytes = try Data(contentsOf: original)
        do {
            let db = try DatabaseManager(path: path)
            try await db.migrate()
            try await db.saveDownloadTask(download)
            try await db.setSetting(key: "fixture_keep", value: "unchanged")
        }
        do {
            let old = try DatabaseQueue(path: path)
            try await old.write { db in
                try db.execute(sql: "DROP TABLE saved_download_subtitles")
                try db.execute(sql: """
                    DELETE FROM grdb_migrations
                    WHERE identifier IN ('v28_saved_download_subtitles', 'v29_saved_subtitle_timing', 'v30_saved_subtitles_per_episode')
                    """)
            }
        }
        do {
            let db = try DatabaseManager(path: path)
            try await db.migrate()
            #expect(try await db.savedDownloadSubtitle(in: target) == nil)
            try await db.saveDownloadSubtitle(prepared, in: target, replacing: nil)
        }
        #expect(try Data(contentsOf: original) == originalBytes)
        // The DB stores admitted bytes, not access to the viewer's file.
        try FileManager.default.moveItem(at: original, to: root.appendingPathComponent("moved.srt"))
        let reopened = try DatabaseManager(path: path)
        try await reopened.migrate()
        let entry = try #require(try await reopened.savedDownloadSubtitle(in: target))
        #expect(entry.subtitle == prepared.subtitle)
        #expect(entry.subtitle.url.isEmpty && entry.subtitle.language == "en")
        let saved = try await reopened.readSavedDownloadSubtitle(in: target, expectedID: entry.subtitle.id)
        #expect(saved.body == originalBytes)
        let restored = try await saved.prepare()
        #expect(restored.timeline.frame(at: 6.750)?.text == nil)
        #expect(restored.timeline.frame(at: 4.250)?.text == "Saved line")
        #expect(restored.timeline.styles == prepared.timeline.styles && !restored.timeline.styles.isEmpty)
        #expect(restored.localFileBody == nil)
        #expect(try await reopened.getSetting(key: "fixture_keep") == "unchanged")
    }

    @Test func identicalCopiesAndOtherEpisodesCannotBorrowTheSavedSubtitle() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let first = download(root, episode: "tt1000345:2:4")
        let second = download(root, episode: "tt1000345:2:4")
        for copy in [first, second] { try await db.saveDownloadTask(copy) }
        let target = try scope(first)
        let sameName = try scope(second)
        let wrongEpisode = try scope(first, episode: "tt1000345:2:5")
        let prepared = try fixture(root)
        try await db.saveDownloadSubtitle(prepared, in: target, replacing: nil)
        #expect(try await db.savedDownloadSubtitle(in: sameName) == nil)
        await #expect(throws: SavedDownloadSubtitle.Failure.self) {
            _ = try await db.savedDownloadSubtitle(in: wrongEpisode)
        }
        let stream = try #require(DownloadPlaybackPolicy.sessionRequest(for: first)?.stream)
        #expect(SavedDownloadSubtitleScope(stream: stream.withStreamURL(root.appendingPathComponent("Other.mkv")),
                                           episodeID: first.episodeId) == nil)
        let restored = try JSONDecoder().decode(StreamInfo.self, from: JSONEncoder().encode(stream))
        #expect(SavedDownloadSubtitleScope(stream: restored, episodeID: first.episodeId) == nil)
    }

    @Test func replaceAndForgetRequireTheDisplayedRevisionAndDoNotTouchTheFiles() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let copy = download(root)
        try await db.saveDownloadTask(copy)
        let target = try scope(copy)
        let first = try fixture(root)
        let second = try fixture(root, name: "Other.fr.srt", caption: "Autre ligne")
        try await db.saveDownloadSubtitle(first, in: target, replacing: nil)
        await #expect(throws: SavedDownloadSubtitle.Failure.self) {
            try await db.saveDownloadSubtitle(second, in: target, replacing: nil)
        }
        try await db.saveDownloadSubtitle(second, in: target, replacing: first.subtitle.id)
        await #expect(throws: SavedDownloadSubtitle.Failure.self) {
            try await db.forgetDownloadSubtitle(in: target, expectedID: first.subtitle.id)
        }
        await #expect(throws: SavedDownloadSubtitle.Failure.self) {
            _ = try await db.readSavedDownloadSubtitle(in: target, expectedID: first.subtitle.id)
        }
        #expect(try await db.savedDownloadSubtitle(in: target)?.subtitle == second.subtitle)
        try await db.forgetDownloadSubtitle(in: target, expectedID: second.subtitle.id)
        #expect(try await db.savedDownloadSubtitle(in: target) == nil)
        for original in [first, second] {
            #expect(try Data(contentsOf: root.appendingPathComponent(original.subtitle.fileName)) == original.localFileBody)
        }
    }

    @Test func guestAndSessionOnlyImportsCannotPersistOrReadSavedData() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let copy = download(root)
        try await db.saveDownloadTask(copy)
        let target = try scope(copy)
        let sessionOnly = try fixture(root, keep: false)
        #expect(sessionOnly.localFileBody == nil && sessionOnly.timeline.frame(at: 5)?.text == "Saved line")
        await #expect(throws: SavedDownloadSubtitle.Failure.self) {
            try await db.saveDownloadSubtitle(sessionOnly, in: target, replacing: nil)
        }
        let prepared = try fixture(root)
        try await db.saveDownloadSubtitle(prepared, in: target, replacing: nil)
        try await db.setSetting(key: SettingsKeys.guestModeEnabled, value: "true")
        await #expect(throws: SavedDownloadSubtitle.Failure.self) {
            _ = try await db.readSavedDownloadSubtitle(in: target, expectedID: prepared.subtitle.id)
        }
        await #expect(throws: SavedDownloadSubtitle.Failure.self) {
            try await db.forgetDownloadSubtitle(in: target, expectedID: prepared.subtitle.id)
        }
        await #expect(throws: SavedDownloadSubtitle.Failure.self) {
            try await db.saveDownloadSubtitle(prepared, in: target, replacing: prepared.subtitle.id)
        }
        try await db.setSetting(key: SettingsKeys.guestModeEnabled, value: nil)
        #expect(try await db.savedDownloadSubtitle(in: target)?.subtitle.id == prepared.subtitle.id)
    }

    @Test func forgettingDownloadsAndResetRemoveOnlyTheirSavedRows() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let first = download(root)
        let second = download(root)
        let prepared = try fixture(root)
        let firstScope = try scope(first)
        let secondScope = try scope(second)
        try await db.saveDownloadTask(first)
        try await db.saveDownloadTask(second)
        try await db.saveDownloadSubtitle(prepared, in: firstScope, replacing: nil)
        try await db.saveDownloadSubtitle(prepared, in: secondScope, replacing: nil)
        try await db.deleteDownloadTask(id: first.id)
        try await db.saveDownloadTask(first)
        #expect(try await db.savedDownloadSubtitle(in: firstScope) == nil)
        #expect(try await db.savedDownloadSubtitle(in: secondScope)?.subtitle == prepared.subtitle)
        try await db.resetAllData()
        try await db.saveDownloadTask(second)
        #expect(try await db.savedDownloadSubtitle(in: secondScope) == nil)
        #expect(try Data(contentsOf: root.appendingPathComponent(prepared.subtitle.fileName)) == prepared.localFileBody)
    }

    #if os(visionOS)
    @MainActor
    @Test func rendersSavedAndFirstSaveActionsAtLargestText() throws {
        guard let output = ProcessInfo.processInfo.environment["VPSTUDIO_SAVED_SUBTITLE_RENDER"] else { return }
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let entry = SavedDownloadSubtitle(subtitle: try fixture(root, name: "Episode 4 — English dialogue.en.srt").subtitle)
        for shown in [nil, entry] {
            let view = VStack(alignment: .leading, spacing: 10) {
                SavedDownloadSubtitleActions(entry: shown, canChoose: true, addAndSave: {}, use: {}, forget: {})
                    .buttonStyle(.plain)
            }
            .padding(20)
            .frame(width: 380, alignment: .leading)
            .background(.black)
            .environment(\.dynamicTypeSize, .accessibility5)
            .environment(\.colorScheme, .dark)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            let data = try #require(renderer.uiImage?.pngData())
            try data.write(to: URL(fileURLWithPath: output, isDirectory: true)
                .appendingPathComponent(shown == nil ? "first-save.png" : "saved-actions.png"))
        }
    }
    #endif
}
