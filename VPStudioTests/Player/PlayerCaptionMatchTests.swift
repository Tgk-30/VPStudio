import SwiftUI
import Testing
@testable import VPStudio

@Suite("Match a line to the dialogue")
@MainActor
struct PlayerCaptionMatchTests {
    private typealias Cue = SubtitleParser.SubtitleCue
    private typealias Access = PlayerCaptionMatch.Access

    @MainActor private final class Availability {
        var owns = true
        var saving = false
    }

    private func load(_ engine: VPPlayerEngine) throws -> VPPlayerEngine.ExternalSubtitleTimingSelection {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("match-\(UUID()).srt")
        defer { try? FileManager.default.removeItem(at: url) }
        try """
            1
            00:00:05,500 --> 00:00:06,800
            Are we there yet?

            2
            00:00:08,120 --> 00:00:09,030
            Look out the window.

            3
            00:00:10,375 --> 00:00:12,000
            The lighthouse is just around the bend.

            4
            00:00:27,000 --> 00:00:28,000
            We made it.
            """.write(to: url, atomically: true, encoding: .utf8)
        engine.loadExternalSubtitles([.init(id: "en", language: "en", fileName: url.lastPathComponent,
                                          url: url.absoluteString, format: .srt)])
        return try #require(engine.externalSubtitleTimingSelection)
    }

    @Test func matchingUsesTheMarkedTimeNotTheSelectionTimeOrPreviousOffset() throws {
        let engine = VPPlayerEngine()
        engine.currentTime = 8
        engine.subtitleOffset = 0.2
        let selection = try load(engine)
        let before = try #require(engine.nativeLoadedSubtitleSnapshot)
        var clockReads = 0
        let access = Access(engine: engine, selection: selection, clock: {
            clockReads += 1
            return 8.125
        }, isAvailable: { true })
        let mark = try #require(access.mark())
        #expect(mark.initialIndex == 1 && mark.lines.map(\.milliseconds) == [-2625, -5, 2250])
        // The timeline keeps moving while the viewer reads the choices.
        engine.currentTime = 9.25
        let result = try #require(access.apply(mark, index: 2))
        #expect(clockReads == 1)
        #expect(engine.currentSubtitleText == "The lighthouse is just around the bend.")
        #expect(engine.externalSubtitleTiming(for: selection)?.milliseconds == 2250)
        #expect(!engine.ownsNativeLoadedSubtitleSnapshot(before))
        #expect(engine.nativeLoadedSubtitleSnapshot?.sources.first?.offset == 2.25)
        #expect(access.undo(result))
        #expect(engine.externalSubtitleTiming(for: selection)?.usesTitleDefault == true)
        #expect(engine.currentSubtitleText == nil && engine.subtitleOffset == 0.2)
        #expect(!access.undo(result))
        #expect(engine.currentTime == 9.25 && !engine.isPlaying && !engine.isPlaybackRequested)
    }

    @Test func directionsAndFractionalCorrectionsAgreeWithTheActualCueLookup() throws {
        let engine = VPPlayerEngine()
        engine.currentTime = 8.125
        engine.subtitleOffset = 1
        let selection = try load(engine)
        let access = Access(engine: engine, selection: selection, isAvailable: { true })
        #expect(engine.setExternalSubtitleTiming(0, for: selection))
        for index in 0...2 {
            let mark = try #require(access.mark())
            let result = try #require(access.apply(mark, index: index))
            #expect(engine.currentSubtitleText == mark.lines[index].text)
            #expect(engine.currentTime == 8.125 && engine.subtitleOffset == 1)
            #expect(access.undo(result))
            let saved = try #require(engine.externalSubtitleTiming(for: selection))
            #expect(!saved.usesTitleDefault && saved.milliseconds == 0)
        }
        #expect(PlayerSubtitleSyncPolicy.describeEffect(-5) == "Showing 0.005s later")
        #expect(PlayerSubtitleSyncPolicy.shortEffect(-5) == "0.005s later")
        #expect(PlayerSubtitleSyncPolicy.shortEffect(2250) == "2.25s earlier")
        #expect(PlayerSubtitleSyncPolicy.shortEffect(0) == "No offset")
        #expect(PlayerSubtitleSyncPolicy.formattedValue(2250) == "+2.25s")
        #expect(PlayerSubtitleSyncPolicy.formattedValue(-1000) == "−1.0s")
    }

    @Test func correctionsStayInsideTheRealHalfOpenCueAndTenSecondLimits() {
        func correction(_ start: Double, _ end: Double = 40, at mark: Double = 10) -> Int? {
            PlayerCaptionMatch.correction(for: .init(id: 1, startTime: start, endTime: end, text: "Line"), at: mark)
        }
        #expect(correction(0) == -10_000 && correction(20) == 10_000)
        #expect(correction(20.0001) == nil && correction(0, at: 10.0001) == nil)
        #expect(correction(10.0003) == 1 && correction(9.9996) == 0)
        #expect(correction(10.0003, 10.001) == nil)
        #expect(correction(-0.001) == nil && correction(.infinity) == nil)
        #expect(correction(.nan) == nil && correction(0, at: .nan) == nil)
        #expect(correction(.greatestFiniteMagnitude) == nil)
        #expect(correction(5, 5) == nil && correction(5, 4) == nil)
        for i in -200...200 {
            let mark = 600.0 + Double(i) / 29.97
            let start = mark + Double(i) / 61.3
            let delta = correction(start, start + 0.002, at: mark)
            let time = mark + Double(delta ?? 100_000) / 1000
            #expect(time >= start && time - start < 0.00101)
        }
    }

    @Test func unsortedOverlapsKeepFileOrderAndDiscardBlankOrDistantLines() throws {
        let engine = VPPlayerEngine()
        engine.currentTime = 10
        let cues: [Cue] = [
            .init(id: 1, startTime: 12, endTime: 14, text: " A sign "),
            .init(id: 2, startTime: 12, endTime: 13, text: "Spoken line"),
            .init(id: 3, startTime: 5, endTime: 13, text: "First"),
            .init(id: 4, startTime: 13, endTime: 14, text: " \n "),
            .init(id: 5, startTime: 22, endTime: 23, text: "Distant")
        ]
        let track = try engine.addEmbeddedTextCopy(.init(cues: cues), session: UUID(), track: 1, name: "Copy", language: "en")
        engine.selectSubtitleTrack(track)
        let access = Access(engine: engine, selection: try #require(engine.externalSubtitleTimingSelection), isAvailable: { true })
        let mark = try #require(access.mark())
        #expect(mark.lines.map(\.text) == ["First", "A sign", "Spoken line"] && mark.initialIndex == 1)
        #expect(access.apply(mark, index: -1) == nil && access.apply(mark, index: 3) == nil)
        engine.currentTime = 100
        #expect(access.mark()?.lines.isEmpty == true)
        engine.currentTime = .nan
        #expect(access.mark() == nil)
    }

    @Test func oldMarksAndUndoCannotOverwriteAnotherEditOrReplacementWithTheSameID() throws {
        let engine = VPPlayerEngine()
        engine.currentTime = 8
        let selection = try load(engine)
        let state = Availability()
        let access = Access(engine: engine, selection: selection, isAvailable: { state.owns })
        let old = try #require(access.mark())
        #expect(engine.setExternalSubtitleTiming(200, for: selection))
        #expect(engine.setExternalSubtitleTiming(nil, for: selection))
        #expect(access.apply(old, index: 0) == nil)
        let current = try #require(access.mark())
        let result = try #require(access.apply(current, index: 1))
        state.owns = false
        #expect(access.mark() == nil && !access.undo(result))
        state.owns = true
        #expect(engine.setExternalSubtitleTiming(900, for: selection))
        #expect(!access.undo(result))
        let pending = try #require(access.mark())
        engine.selectSubtitleTrack(-1)
        #expect(access.apply(pending, index: 0) == nil)
        engine.resetSessionState()
        engine.currentTime = 8
        let replacement = try load(engine)
        let next = Access(engine: engine, selection: replacement, isAvailable: { true })
        #expect(selection.trackID == replacement.trackID)
        #expect(next.apply(pending, index: 0) == nil && !next.undo(result))
        #expect(engine.externalSubtitleTiming(for: replacement)?.usesTitleDefault == true)
    }

    @Test func matchingATranslationCannotChangeTheOriginal() throws {
        let engine = VPPlayerEngine()
        engine.currentTime = 8
        let selection = try load(engine)
        #expect(engine.setExternalSubtitleTiming(440, for: selection))
        let source = try #require(engine.subtitleTranslationSource)
        let cues = source.cues.map { Cue(id: $0.id, startTime: $0.startTime, endTime: $0.endTime, text: "Ligne \($0.id)") }
        let track = try engine.installSubtitleTranslation(cues, from: source, language: .french)
        engine.selectSubtitleTrack(track)
        let access = Access(engine: engine, selection: try #require(engine.externalSubtitleTimingSelection), isAvailable: { true })
        let mark = try #require(access.mark())
        let matched = try #require(access.apply(mark, index: 0))
        #expect(engine.currentSubtitleText == "Ligne 1")
        engine.selectSubtitleTrack(selection.trackID)
        let original = try #require(engine.externalSubtitleTimingSelection)
        #expect(!access.undo(matched) && engine.externalSubtitleTiming(for: original)?.milliseconds == 440)
    }

    @Test func combinedFilesExcludeAdjacentDialogueAndRetireMarksAtEpisodeChanges() throws {
        let engine = VPPlayerEngine()
        engine.currentTime = 603
        engine.duration = 1800
        let cues: [Cue] = [
            .init(id: 1, startTime: 599, endTime: 601, text: "Previous episode"),
            .init(id: 2, startTime: 601, endTime: 602, text: "Here"),
            .init(id: 3, startTime: 1199, endTime: 1200, text: "Last line"),
            .init(id: 4, startTime: 1200, endTime: 1202, text: "Next episode")
        ]
        let track = try engine.addEmbeddedTextCopy(.init(cues: cues), session: UUID(), track: 2, name: "Copy", language: "en")
        engine.selectSubtitleTrack(track)
        let access = Access(engine: engine, selection: try #require(engine.externalSubtitleTimingSelection), isAvailable: { true })
        let chapters: [VPPlayerEngine.ChapterInfo] = [
            .init(id: 0, title: "S02E01", startTime: 0, endTime: 600),
            .init(id: 1, title: "S02E04", startTime: 600, endTime: 1200),
            .init(id: 2, title: "S02E06", startTime: 1200, endTime: 1800)
        ]
        func choose(_ episode: Int, partial: Bool = false) {
            engine.loadChapters(partial ? [chapters[1]] : chapters, episodeID: "episode-\(episode)",
                                coordinate: .init(season: 2, episode: episode), fileName: "Series.S02E01E04E06.mkv")
        }
        choose(4, partial: true)
        #expect(access.mark() == nil)
        choose(4)
        let mark = try #require(access.mark())
        #expect(mark.lines.map(\.text) == ["Here"] && mark.lines.first?.milliseconds == -2000)
        engine.currentTime = 1198
        #expect(access.mark()?.lines.map(\.text) == ["Last line"])
        engine.currentTime = 1200
        #expect(access.mark() == nil)
        choose(6)
        #expect(access.apply(mark, index: 0) == nil)
        #expect(access.mark()?.lines.map(\.text) == ["Next episode"])
    }

    #if os(visionOS)
    @Test func roomMatchRetiresOnDismissSaveAndLostInventory() throws {
        let engine = VPPlayerEngine()
        engine.currentTime = 8
        let selection = try load(engine)
        let picker = engine.immersiveTrackPicker
        let state = Availability()
        let timing = ImmersiveTrackPicker.TimingAccess.loadedTrack(engine: engine, selection: selection, trackName: "English",
            isAvailable: { true }, canSaveTitleDefault: { true }, saveTitleDefault: { false },
            defaultSavePhase: { state.saving ? .saving : .idle })
        func open() throws -> (UUID, Access) {
            picker.showSubtitles(choices: [], ownsInventory: { state.owns }, timing: timing) { _ in false }
            let id = try #require(picker.presentation?.id)
            #expect(picker.openCaptionTiming(from: id))
            let menu = try #require(picker.presentation?.id)
            return (menu, try #require(picker.captionTiming(in: menu)?.match))
        }
        let (id, access) = try open()
        let mark = try #require(access.mark())
        state.saving = true
        #expect(picker.captionTiming(in: id)?.match == nil && access.apply(mark, index: 2) == nil)
        state.saving = false
        state.owns = false
        #expect(access.mark() == nil)
        state.owns = true
        picker.dismiss(id)
        let (newID, current) = try open()
        #expect(access.apply(mark, index: 2) == nil)
        #expect(current.apply(mark, index: 2) == nil)
        let next = try #require(current.mark())
        let receipt = try #require(current.apply(next, index: 2))
        #expect(picker.captionTiming(in: newID)?.milliseconds == 2375)
        picker.dismiss(newID)
        #expect(!current.undo(receipt))
        let (_, reopened) = try open()
        #expect(!reopened.undo(receipt))
        #expect(engine.externalSubtitleTiming(for: selection)?.milliseconds == 2375)
    }

    @Test func renderedDockAndLineStatesStayWithinTheWindow() throws {
        let engine = VPPlayerEngine()
        engine.currentTime = 8.125
        let selection = try load(engine)
        let access = Access(engine: engine, selection: selection, isAvailable: { true })
        let mark = try #require(access.mark())
        let result = try #require(access.apply(mark, index: 1))
        engine.currentTime = 60
        let empty = try #require(access.mark())
        let choice = PlayerDockSubtitles.Choice(id: .loaded(selection.trackID), track: .init(name: "English", language: "en"),
            selected: true, select: { Issue.record(); return false })
        let target = try #require(PlayerDockSubtitleTiming.Target(choices: [choice], revision: selection.revision))
        let timing = PlayerDockSubtitleTiming(target: target, track: "English · Extended edition", milliseconds: -5,
            scope: .track(usesTitleDefault: false), match: access, perform: { _ in Issue.record() })
        for (name, window, size) in [
            ("standard", CGSize(width: 920, height: 540), DynamicTypeSize.large),
            ("short", CGSize(width: 320, height: 340), .large),
            ("narrowAX", CGSize(width: 320, height: 340), .accessibility5),
            ("wideAX", CGSize(width: 940, height: 560), .accessibility5)
        ] {
            let limit = PlayerToolsMenuSize(container: window, usesAccessibilityText: size.isAccessibilitySize)
            func render(_ key: String, _ view: some View, maxHeight: CGFloat) throws {
                let content = view.buttonStyle(.plain).background(Color(white: 0.07))
                    .environment(\.dynamicTypeSize, size).environment(\.colorScheme, .dark)
                let image = try #require(ImageRenderer(content: content).uiImage)
                #expect(image.size.height <= maxHeight + 1 && image.size.width <= limit.maxWidth + 1)
                #expect(image.size.height >= 120)
                if let dir = ProcessInfo.processInfo.environment["VPSTUDIO_DOCK_OUT"] {
                    try #require(image.pngData()).write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name)-\(key).png"))
                }
            }
            let panel = PlayerDockSubtitles(choices: [choice], isOff: false, canFind: false, container: window,
                choose: { _ in Issue.record() }, turnOff: {}, manage: {}, find: {}, close: {}, timing: timing, syncTarget: target)
            try render("manual", panel, maxHeight: limit.maxHeight)
            let steps: [(String, PlayerCaptionMatchStep)] = [
                ("first", .choose(mark, 0)), ("last", .choose(mark, 2)), ("middle", .choose(mark, 1)),
                ("matched", .matched(result)), ("empty", .choose(empty, 0)), ("expired", .unavailable)
            ]
            for (label, step) in steps {
                let tools = PlayerCaptionMatchTools(access: access, compact: true, step: step) { _ in EmptyView() }
                let card = tools.frame(width: min(limit.maxWidth, size.isAccessibilitySize ? 480 : 384) - 24)
                try render(label, card, maxHeight: limit.maxHeight - 84)
            }
        }
    }
    #endif
}
