import AVFoundation
import Foundation
import Testing
@testable import VPStudio

@Suite("Text copy from a direct local caption")
@MainActor
struct NativeLocalEmbeddedTextCopyTests {
    @Test func localTimingUsesTheOwnedCopyActionAndDismissalRetiresIt() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"),
                                encoding: .utf8)
        let close = try #require(source.range(of: "private func closeSubtitlePicker()"))
        let sheet = try #require(source.range(of: "private var subtitlePickerSheet:", range: close.upperBound..<source.endIndex))
        #expect(source[close.upperBound..<sheet.lowerBound].contains("cancelEmbeddedTextCopy()"))
        #expect(source.contains("intent: .adjustTiming"))
        #expect(source.contains("PlayerEmbeddedTextCopyOperation.perform("))
        #expect(source.contains("if selectExternalSubtitle(index: id) { showSubtitleTiming() }"))
    }

    @Test func makesAnExactSourceClockCopyWithoutReplacingItsOriginal() async throws {
        let url = fixture("NativeLocalEmbeddedCaption")
        let original = try Data(contentsOf: url)
        let item = AVPlayerItem(url: url)
        let group = try #require(try await item.asset.loadMediaSelectionGroup(for: .legible))
        let option = try #require(group.options.first { !$0.hasMediaCharacteristic(.containsOnlyForcedSubtitles) })
        item.select(option, in: group)
        let request = try #require(NativeLocalEmbeddedTextCopy.request(item: item, group: group, option: option, sourceURL: url))
        #expect(request.selection == .onlyTrack)
        let timeline = try await NativeLocalEmbeddedTextCopy.prepare(request)
        #expect(timeline.cues.map(\.text) == ["First local cue", "Second local cue"])
        #expect(timeline.cues.map(\.startTime) == [1.123, 3.0])
        #expect(timeline.cues.map(\.endTime) == [2.345, 4.5])
        #expect(timeline.frame(at: 1.123)?.text == "First local cue")
        #expect(timeline.frame(at: 2.345)?.text == nil)
        #expect(timeline.frame(at: 3.25)?.text == "Second local cue")
        #expect(item.currentMediaSelection.selectedMediaOption(in: group) == option)
        #expect(try Data(contentsOf: url) == original)

        let engine = VPPlayerEngine()
        engine.currentTime = 2.1
        let key = ExternalSubtitleCatalogKey.localEmbeddedTextCopy(sourceID: "original", language: request.selection.language)
        let id = try engine.addEmbeddedTextCopy(timeline, key: key, name: "English", language: "en")
        #expect(engine.isEmbeddedTextCopy(id) && engine.selectedSubtitleTrack < 0)
        #expect(try engine.addEmbeddedTextCopy(timeline, key: key, name: "English", language: "en") == id)
        engine.selectSubtitleTrack(id)
        #expect(engine.currentSubtitleText == "First local cue")
        let selection = try #require(engine.externalSubtitleTimingSelection)
        #expect(engine.setExternalSubtitleTiming(1_000, for: selection))
        #expect(engine.currentSubtitleText == "Second local cue")
        #expect(engine.currentTime == 2.1 && !engine.isPlaying)
    }

    @Test func timingShortcutCopiesAndUsesTheExactTrackWithoutRestartingOrDuplicatingIt() async throws {
        let url = fixture("NativeLocalEmbeddedCaption")
        let bytes = try Data(contentsOf: url)
        let item = AVPlayerItem(url: url)
        let group = try #require(try await item.asset.loadMediaSelectionGroup(for: .legible))
        let option = try #require(regular(in: group).first)
        item.select(option, in: group)
        let request = try #require(NativeLocalEmbeddedTextCopy.request(item: item, group: group, option: option, sourceURL: url))
        let player = AVPlayer(playerItem: item)
        let engine = VPPlayerEngine()
        engine.currentTime = 2.1
        let key = ExternalSubtitleCatalogKey.localEmbeddedTextCopy(sourceID: "paused-native", language: request.selection.language)
        var reads = 0, installs = 0, opens = 0
        func run(_ intent: PlayerEmbeddedTextCopyOperation.Intent, hasSpace: Bool) async throws {
            try await PlayerEmbeddedTextCopyOperation.perform(intent: intent, ownsRequest: { true },
                existing: { engine.loadedSubtitleTrackID(for: key) }, hasSpace: { hasSpace }, prepare: {
                    reads += 1
                    return try await NativeLocalEmbeddedTextCopy.prepare(request)
                }, install: { timeline in
                    installs += 1
                    return try engine.addEmbeddedTextCopy(timeline, key: key, name: "English", language: "en")
                }, useForTiming: { id in
                    item.select(nil, in: group)
                    engine.selectSubtitleTrack(id)
                    opens += 1
                })
        }
        try await run(.adjustTiming, hasSpace: true)
        let id = try #require(engine.loadedSubtitleTrackID(for: key))
        #expect(engine.selectedSubtitleTrack == id)
        #expect(engine.currentSubtitleText == "First local cue")
        let track = try #require(engine.externalSubtitleTimingSelection)
        #expect(engine.setExternalSubtitleTiming(1_000, for: track))
        #expect(engine.currentSubtitleText == "Second local cue")
        item.select(option, in: group)
        engine.selectSubtitleTrack(-1)
        try await run(.adjustTiming, hasSpace: false)
        #expect(engine.selectedSubtitleTrack == id && engine.currentSubtitleText == "Second local cue")
        #expect(reads == 1 && installs == 1 && opens == 2)
        #expect(engine.currentTime == 2.1 && player.currentItem === item && player.rate == 0)
        #expect(try Data(contentsOf: url) == bytes)
    }

    @Test func oldCopyCannotInstallOrOpenTimingAfterReturningToTheSameTrack() async throws {
        let (hold, release) = AsyncStream<Void>.makeStream()
        defer { release.finish() }
        var entered = false
        var current = UUID()
        let selection = current
        var installed = false, opened = false
        let copy = Task {
            try await PlayerEmbeddedTextCopyOperation.perform(intent: .adjustTiming,
                ownsRequest: { current == selection }, existing: { nil }, hasSpace: { true }, prepare: {
                    entered = true
                    var iterator = hold.makeAsyncIterator()
                    _ = await iterator.next()
                    return SubtitleCueTimeline(cues: [.init(id: 1, startTime: 1, endTime: 2, text: "Held cue")])
                }, install: { _ in installed = true; return 0 }, useForTiming: { _ in opened = true })
        }
        for _ in 0..<100 {
            if entered { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(entered)
        current = UUID() // Dismiss and reopen the same caption with a new request.
        release.finish()
        await #expect(throws: CancellationError.self) { try await copy.value }
        #expect(!installed && !opened)
    }

    @Test func addingForTranslationDoesNotOpenTimingOrReplaceTheCurrentTrack() async throws {
        var reads = 0, installs = 0
        try await PlayerEmbeddedTextCopyOperation.perform(intent: .addOnly, ownsRequest: { true },
            existing: { nil }, hasSpace: { true }, prepare: {
                reads += 1
                return SubtitleCueTimeline(cues: [.init(id: 1, startTime: 1, endTime: 2, text: "Copy")])
            }, install: { _ in installs += 1; return 10 },
            useForTiming: { _ in Issue.record("Adding a copy alone must not open timing.") })
        #expect(reads == 1 && installs == 1)
    }

    @Test func bilingualCopiesFollowTheSelectedLanguageAndKeepTheirOwnTiming() async throws {
        let url = fixture("WatchTogetherSilent")
        let original = try Data(contentsOf: url)
        let item = AVPlayerItem(url: url)
        let group = try #require(try await item.asset.loadMediaSelectionGroup(for: .legible))
        let engine = VPPlayerEngine()
        var ids: [Int] = []
        for (tag, cue) in [("en", "Independent English captions"), ("fr", "Sous-titres français indépendants")] {
            let option = try #require(regular(in: group).first { $0.extendedLanguageTag == tag })
            item.select(option, in: group)
            let request = try #require(NativeLocalEmbeddedTextCopy.request(item: item, group: group, option: option, sourceURL: url))
            #expect(request.selection == .language(tag, inventory: ["en", "fr"]))
            let timeline = try await NativeLocalEmbeddedTextCopy.prepare(request)
            #expect(timeline.cues.map(\.text) == [cue])
            #expect(timeline.cues.map(\.startTime) == [0])
            #expect(timeline.cues.map(\.endTime) == [11.9])
            let key = ExternalSubtitleCatalogKey.localEmbeddedTextCopy(sourceID: "same-movie", language: request.selection.language)
            let id = try engine.addEmbeddedTextCopy(timeline, key: key, name: option.displayName, language: tag)
            #expect(try engine.addEmbeddedTextCopy(timeline, key: key, name: option.displayName, language: tag) == id)
            #expect(item.currentMediaSelection.selectedMediaOption(in: group) == option)
            ids.append(id)
        }
        try #require(Set(ids).count == 2)
        #expect(try Data(contentsOf: url) == original)
        engine.currentTime = 0.5
        engine.selectSubtitleTrack(ids[0])
        #expect(engine.currentSubtitleText == "Independent English captions")
        engine.selectSubtitleTrack(ids[1])
        let frenchTiming = try #require(engine.externalSubtitleTimingSelection)
        #expect(engine.setExternalSubtitleTiming(-1_000, for: frenchTiming))
        #expect(engine.currentSubtitleText == nil)
        engine.selectSubtitleTrack(ids[0])
        #expect(engine.currentSubtitleText == "Independent English captions")
        engine.selectSubtitleTrack(ids[1])
        #expect(engine.currentSubtitleText == nil)
        #expect(engine.currentTime == 0.5 && !engine.isPlaying)
    }

    @Test(arguments: [false, true])
    func authoredChapterTextIsNotPartOfTheCaptionInventory(bilingual: Bool) async throws {
        let url = fixture(bilingual ? "NativeMediaISOChapterTrack" : "NativeLocalChapteredCaption")
        let bytes = try Data(contentsOf: url)
        let item = AVPlayerItem(url: url)
        let group = try #require(try await item.asset.loadMediaSelectionGroup(for: .legible))
        try #require(try await item.asset.loadTracks(withMediaCharacteristic: .legible).contains { $0.mediaType == .text })
        let tag = bilingual ? "fr" : "en"
        let option = try #require(regular(in: group).first { $0.extendedLanguageTag == tag })
        item.select(option, in: group)
        let request = try #require(NativeLocalEmbeddedTextCopy.request(item: item, group: group, option: option, sourceURL: url))
        #expect(request.selection == (bilingual ? .language("fr", inventory: ["en", "fr"]) : .onlyTrack))
        let timeline = try await NativeLocalEmbeddedTextCopy.prepare(request)
        if bilingual {
            #expect(timeline.cues.map(\.text) == ["Sous-titres français indépendants"])
            #expect(timeline.frame(at: 6.125)?.text == "Sous-titres français indépendants")
        } else {
            #expect(timeline.cues.map(\.startTime) == [14, 24])
            #expect(timeline.cues.map(\.endTime) == [24, 40])
            #expect(timeline.cues.map(\.text) == ["The harbor lights guide the watch.", "The lighthouse is clear tonight."])
        }
        #expect(item.currentMediaSelection.selectedMediaOption(in: group) == option)
        #expect(try Data(contentsOf: url) == bytes)
    }

    @Test func unrelatedLegibleTextStillBlocksACopy() async throws {
        var bytes = try Data(contentsOf: fixture("NativeLocalChapteredCaption"))
        let association = Data([0, 0, 0, 12, 0x63, 0x68, 0x61, 0x70, 0, 0, 0, 3])
        var removed = 0
        while let range = bytes.range(of: association) {
            bytes.replaceSubrange(range.lowerBound + 4 ..< range.lowerBound + 8, with: "free".utf8)
            removed += 1
        }
        try #require(removed == 2)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).mp4")
        try bytes.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let asset = AVURLAsset(url: url)
        try #require(try await asset.loadTracks(withMediaCharacteristic: .legible).contains { $0.mediaType == .text })
        await #expect(throws: NativeISOSampleCatalog.Failure.unsupported) {
            _ = try await NativeLocalEmbeddedTextCopy.prepare(.init(fileURL: url, selection: .onlyTrack))
        }
    }

    @Test func refusesAmbiguousOptionsAndASelectedOptionForAnotherFile() async throws {
        let multiple = fixture("NativeLocalAmbiguousCaptions")
        let item = AVPlayerItem(url: multiple)
        let group = try #require(try await item.asset.loadMediaSelectionGroup(for: .legible))
        let english = regular(in: group).filter { $0.extendedLanguageTag == "en" }
        try #require(english.count == 2)
        for option in english {
            #expect(NativeLocalEmbeddedTextCopy.request(item: item, group: group, option: option, sourceURL: multiple) == nil)
        }
        let french = try #require(regular(in: group).first { $0.extendedLanguageTag == "fr" })
        let request = try #require(NativeLocalEmbeddedTextCopy.request(item: item, group: group, option: french, sourceURL: multiple))
        #expect(request.selection == .language("fr", inventory: ["en", "en", "fr"]))
        let timeline = try await NativeLocalEmbeddedTextCopy.prepare(request)
        #expect(timeline.cues.map(\.text) == ["Panneau français"])
        await #expect(throws: NativeISOSampleCatalog.Failure.unsupported) {
            _ = try await NativeLocalEmbeddedTextCopy.prepare(.init(fileURL: multiple, selection: .onlyTrack))
        }
        await #expect(throws: NativeISOSampleCatalog.Failure.unsupported) {
            _ = try await NativeLocalEmbeddedTextCopy.prepare(.init(fileURL: multiple,
                selection: .language("en", inventory: ["en", "en", "fr"])))
        }
        await #expect(throws: NativeISOSampleCatalog.Failure.unsupported) {
            _ = try await NativeLocalEmbeddedTextCopy.prepare(.init(fileURL: multiple,
                selection: .language("fr", inventory: ["en", "fr"])))
        }
        let single = fixture("NativeLocalEmbeddedCaption")
        let singleItem = AVPlayerItem(url: single)
        let singleGroup = try #require(try await singleItem.asset.loadMediaSelectionGroup(for: .legible))
        let regular = try #require(regular(in: singleGroup).first)
        #expect(NativeLocalEmbeddedTextCopy.request(item: singleItem, group: singleGroup, option: regular, sourceURL: multiple) == nil)
        if let forced = singleGroup.options.first(where: { $0.hasMediaCharacteristic(.containsOnlyForcedSubtitles) }) {
            #expect(NativeLocalEmbeddedTextCopy.request(item: singleItem, group: singleGroup, option: forced, sourceURL: single) == nil)
        }
    }

    @Test func languageKeysKeepVariantsAndRejectUnknownMetadata() {
        #expect(NativeLocalEmbeddedTextCopy.languageKey("fre") == "fr")
        #expect(NativeLocalEmbeddedTextCopy.languageKey("por-BR") == "pt-br")
        #expect(NativeLocalEmbeddedTextCopy.languageKey("pt-PT") == "pt-pt")
        #expect(NativeLocalEmbeddedTextCopy.languageKey("zh-Hant") == "zh-hant")
        #expect(NativeLocalEmbeddedTextCopy.languageKey("zh-Hans") == "zh-hans")
        for raw in [nil, "", "und", "mul", "zxx", "mis", "foo", "en--GB", "en GB"] as [String?] {
            #expect(NativeLocalEmbeddedTextCopy.languageKey(raw) == nil)
        }
    }

    @Test func aCancelledCopyDoesNotReadTheFile() async {
        let file = fixture("NativeLocalEmbeddedCaption")
        let attempt = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await NativeLocalEmbeddedTextCopy.prepare(.init(fileURL: file, selection: .onlyTrack))
        }
        await #expect(throws: CancellationError.self) { _ = try await attempt.value }
    }

    private func regular(in group: AVMediaSelectionGroup) -> [AVMediaSelectionOption] {
        group.options.filter { !$0.hasMediaCharacteristic(.containsOnlyForcedSubtitles) }
    }

    private func fixture(_ name: String) -> URL {
        TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/NativeMedia").appendingPathComponent(name).appendingPathExtension("mp4")
    }
}
