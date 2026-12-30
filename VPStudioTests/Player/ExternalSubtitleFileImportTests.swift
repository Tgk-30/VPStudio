import Foundation
import Testing
#if canImport(UIKit)
import SwiftUI
import UIKit
#endif
@testable import VPStudio

@Suite("Local subtitle files")
@MainActor
struct ExternalSubtitleFileImportTests {
    @Test(arguments: [
        ("Episode.en.srt", "en"), ("Episode.eng-US.srt", "en-US"),
        ("Episode.zh-Hant-TW.vtt", "zh-Hant-TW"), ("Movie.pt_BR.ass", "pt-BR"),
        ("episode.fr.VTT", "fr"), ("Movie.HDR.srt", ""), ("und.srt", ""),
        ("Season.en.extra.srt", ""), ("Movie - en.srt", ""), ("Movie.und.srt", ""),
        ("Movie.ja.SDH.srt", "ja"), ("Movie.zh-Hant-TW.cc.vtt", "zh-Hant-TW"),
        ("Movie.eng-US.forced.ass", "en-US"), ("Movie.sdh.ja.srt", "ja"),
        ("Movie.ja.extra.forced.srt", ""), ("Movie.ja.forced.sdh.srt", ""),
        ("Movie.ja.sdh.forced.srt", ""), ("Movie.ja.sdh.cc.srt", ""), ("Movie.sdh.srt", ""),
        ("Movie.forced.srt", ""), ("Movie.und.sdh.srt", ""), ("Movie.hi.srt", "hi")
    ])
    func automaticLanguageReadsOnlyARecognizedTerminalTag(_ example: (String, String)) {
        #expect(SubtitleFileLanguage.automatic.code(for: example.0) == example.1)
    }

    @Test func theDeclaredLanguageAndNotSpecifiedBothOverrideTheFilename() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let file = try fixture.file("Existing.en.sdh.srt", content: Fixture.srt)
        let original = try Data(contentsOf: file)
        let french = try await ExternalSubtitleFileImportTransaction.prepareFile(file, language: .language("fr"))
        let unspecified = try await ExternalSubtitleFileImportTransaction.prepareFile(file, language: .unspecified)
        #expect(french.subtitle.language == "fr" && unspecified.subtitle.language.isEmpty)
        #expect(french.subtitle.downloadURL == nil && unspecified.subtitle.downloadURL == nil)
        #expect(french.timeline.cues.map(\.text) == unspecified.timeline.cues.map(\.text))
        #expect(french.timeline.cues.map(\.startTime) == unspecified.timeline.cues.map(\.startTime))
        #expect(french.timeline.cues.map(\.endTime) == unspecified.timeline.cues.map(\.endTime))
        #expect(try Data(contentsOf: file) == original)
    }

    @Test func localFileAddsASelectableTrackWithoutRetainingOrOwningItsURL() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let local = try fixture.file("Episode.en.VTT", content: """
            WEBVTT

            00:00:02.500 --> 00:00:05.000
            Local caption
            """)
        let existing = try fixture.file("existing.srt", content: Fixture.srt)
        let original = try Data(contentsOf: local)
        let engine = VPPlayerEngine()
        engine.currentTime = 3
        let initial = try PreparedExternalSubtitle.loadLocalFile(existing)
        let initialTrack = try engine.addPreparedExternalSubtitle(initial, key: .localFile(initial.subtitle.id))
        engine.selectSubtitleTrack(initialTrack)
        #expect(engine.currentSubtitleText == "Existing caption")

        var selectedID: Int?
        try await ExternalSubtitleFileImportTransaction.validateAndCommit(local, isCurrent: { true }) { prepared in
            #expect(prepared.subtitle.fileName == "Episode.en.VTT")
            #expect(prepared.subtitle.format == .vtt)
            #expect(prepared.subtitle.downloadURL == nil)
            let newID = try engine.addPreparedExternalSubtitle(prepared, key: .localFile(prepared.subtitle.id))
            engine.selectSubtitleTrack(newID)
            selectedID = newID
        }
        let imported = try #require(selectedID)
        #expect(engine.isLocalFileSubtitleTrack(imported))
        #expect(engine.currentSubtitleText == "Local caption")
        #expect(engine.currentTime == 3)
        #expect(try Data(contentsOf: local) == original)
        try FileManager.default.removeItem(at: local) // The fixture simulates loss of the picked file.
        engine.selectSubtitleTrack(initialTrack)
        #expect(engine.currentSubtitleText == "Existing caption")
        engine.selectSubtitleTrack(imported)
        #expect(engine.currentSubtitleText == "Local caption")
        engine.updateSubtitleText(at: 5)
        #expect(engine.currentSubtitleText == nil)
    }

    @Test(arguments: ["ass", "ssa"])
    func dialogueFormatsLoadAsText(_ suffix: String) throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let file = try fixture.file("signs.\(suffix)", content: """
            [Events]
            Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
            Dialogue: 0,0:00:02.00,0:00:04.00,Default,,0,0,0,,{\\i1}Dialogue text{\\i0}
            """)
        let prepared = try PreparedExternalSubtitle.loadLocalFile(file)
        #expect(prepared.timeline.frame(at: 3)?.text == "Dialogue text")
        #expect(prepared.timeline.frame(at: 3)?.formatted?.dialogue == [.init(text: "Dialogue text", emphasis: .italic)])
    }

    @Test func declaredSSAStyleIsPortableTimedTextAndNotAWindowPositionOverride() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let source = try fixture.file("export.ssa", content: #"""
            [Script Info]
            ScriptType: v4.00
            [V4 Styles]
            Format: Name, Bold, Italic, Alignment
            Style: Legacy,-1,0,11
            [Events]
            Format: Marked, Style, Start, End, Text
            Dialogue: Marked=0,*Legacy,0:00:01.00,0:00:02.00,{\pos(100,100)}Upper sign, readable
            Dialogue: Marked=0,*Legacy,0:00:02.00,0:00:03.00,{\p1}m 0 0 l 100 40
            """#)
        let prepared = try PreparedExternalSubtitle.loadLocalFile(source)
        let first = try #require(prepared.timeline.frame(at: 1))
        #expect(first.text == "Upper sign, readable")
        #expect(first.formatted?.dialogue == [.init(text: "Upper sign, readable", emphasis: .bold)])
        #expect(first.formatted?.positioned.isEmpty == true)
        #expect(prepared.timeline.frame(at: 2)?.text == nil)
    }

    @Test(arguments: ["ass", "ssa"])
    func authoredPositionSeparatesAnImportedSignFromOverlappingDialogue(_ suffix: String) throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let events = suffix == "ass" ? #"""
            [Events]
            Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
            Dialogue: 0,0:00:01.00,0:00:04.00,Default,,0,0,0,,{\an7\pos(128,72)\i1}North Gate
            Dialogue: 0,0:00:02.00,0:00:05.00,Default,,0,0,0,,Wait for me.
            """# : #"""
            [Events]
            Format: Marked, Style, Start, End, Text
            Dialogue: Marked=0,Default,0:00:01.00,0:00:04.00,{\a5\pos(128,72)\i1}North Gate
            Dialogue: Marked=0,Default,0:00:02.00,0:00:05.00,Wait for me.
            """#
        let source = try fixture.file("signs.\(suffix)", content: "[Script Info]\nPlayResX: 1280\nPlayResY: 720\n" + events)
        let prepared = try PreparedExternalSubtitle.loadLocalFile(source)
        let settings = "line:10.00000%,start position:10.00000%,line-left align:left"
        let expectedPlacement = try #require(NativeWindowCaptionContent.Placement(settings: settings))
        #expect(prepared.timeline.frame(at: 0.99)?.text == nil)
        #expect(prepared.timeline.frame(at: 1)?.formatted?.dialogue.isEmpty == true)
        let content = try #require(prepared.timeline.frame(at: 2)?.formatted)
        #expect(content.dialogue == [.init(text: "Wait for me.")])
        #expect(content.positioned == [
            .init(runs: [.init(text: "North Gate", emphasis: .italic)], placement: expectedPlacement)
        ])
        let sign = try #require(prepared.timeline.cues.first)
        #expect(prepared.timeline.styles[sign.id]?.placement?.webVTTSettings == settings)
        #expect(prepared.timeline.frame(at: 4)?.text == "Wait for me.")
        #expect(prepared.timeline.frame(at: 4)?.formatted == nil)
        #expect(prepared.timeline.frame(at: 5)?.text == nil)
    }

    @Test(arguments: [
        ("1280", "720", #"\pos(1280.1,72)"#),
        ("1280", "720", #"\pos(nan,72)"#),
        ("1280", "0", #"\pos(128,72)"#),
        ("1280", "32769", #"\pos(128,72)"#),
        ("1280", "720", #"\move(128,72,256,144)\pos(128,72)"#),
        ("1280", "720", #"\t(0,500,\pos(128,72))"#)
    ])
    func unsupportedASSPositionKeepsReadableDialogue(_ example: (String, String, String)) throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let (width, height, tag) = example
        let source = try fixture.file("fallback.ass", content: #"""
            [Script Info]
            PlayResX: \#(width)
            PlayResY: \#(height)
            [Events]
            Format: Start, End, Text
            Dialogue: 0:00:01.00,0:00:04.00,{\an7\i1\#(tag)}Readable sign
            """#)
        let prepared = try PreparedExternalSubtitle.loadLocalFile(source)
        let formatted = try #require(prepared.timeline.frame(at: 1)?.formatted)
        #expect(formatted.dialogue == [.init(text: "Readable sign", emphasis: .italic)])
        #expect(formatted.positioned.isEmpty)
    }

    @Test func subRipKeepsMixedTimingAndStylesWithoutTrustingDuplicateCueNumbers() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let file = try fixture.file("styled.srt", content: """
            7
            00:00:01,250\t-->\t00:00:02,250 X1:021 X2:106 Y1:010 Y2:062
            <B><i>Café &amp; &lt;lead&gt;</i></B>

            7
            00:00:02,250 --> 00:00:03,250
            <U>Another voice</U>

            7
            00:00:04,000 --> 00:00:05,000
            <font color="#ff0000">Readable fallback</font>
            """)
        let prepared = try PreparedExternalSubtitle.loadLocalFile(file)
        #expect(prepared.timeline.cues.map(\.id) == [1, 2, 3])
        let first = try #require(prepared.timeline.frame(at: 1.25))
        #expect(first.text == "Café & <lead>")
        #expect(first.formatted?.dialogue == [.init(text: "Café & <lead>", emphasis: [.bold, .italic])])
        let second = try #require(prepared.timeline.frame(at: 2.25))
        #expect(second.text == "Another voice")
        #expect(second.formatted?.dialogue == [.init(text: "Another voice", emphasis: .underline)])
        #expect(prepared.timeline.frame(at: 3.25)?.text == nil)
        let plain = try #require(prepared.timeline.frame(at: 4))
        #expect(plain.text == "Readable fallback" && plain.formatted == nil)
    }

    @Test func aLiteralStageDirectionRemainsASelectableTimedCaption() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let file = try fixture.file("Stage.en.srt", content: """
            1
            00:00:01,250 --> 00:00:02,750
            <DOOR CREAKS>
            """)
        let original = try Data(contentsOf: file)
        let prepared = try PreparedExternalSubtitle.loadLocalFile(file)
        let engine = VPPlayerEngine()
        engine.currentTime = 1.25
        engine.installPreparedExternalSubtitle(prepared)
        #expect(engine.currentSubtitleText == "<DOOR CREAKS>" && !engine.isPlaying)
        engine.updateSubtitleText(at: 2.75)
        #expect(engine.currentSubtitleText == nil)
        #expect(try Data(contentsOf: file) == original)
    }

    @Test(arguments: [false, true])
    func subRipImportShowsBothCuesAndClearsAtTheEnd(withNumberedBoundary: Bool) async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let content = (withNumberedBoundary ? "17\n" : "")
            + "00:00:02,000 --> 00:00:04,000\n<i>First harbour signal.</i>\n"
            + (withNumberedBoundary ? "7\n18\n" : "\n")
            + "00:00:04,000-->00:00:06,500\nSecond harbour signal.\n"
        let file = try fixture.file("Harbour.en.srt", content: content)
        let engine = VPPlayerEngine()
        engine.currentTime = 2
        var prepared: PreparedExternalSubtitle?
        try await ExternalSubtitleFileImportTransaction.validateAndCommit(file, isCurrent: { true }) { track in
            let selected = try engine.addPreparedExternalSubtitle(track, key: .localFile(track.subtitle.id))
            engine.selectSubtitleTrack(selected)
            prepared = track
        }
        let timeline = try #require(prepared).timeline
        let first = withNumberedBoundary ? "First harbour signal.\n7" : "First harbour signal."
        #expect(engine.currentTime == 2 && engine.currentSubtitleText == first)
        #expect(timeline.cues.map(\.id) == [1, 2])
        #expect(timeline.frame(at: 2)?.formatted?.dialogue.first == .init(text: "First harbour signal.", emphasis: .italic))
        #expect(engine.currentSubtitleText == timeline.frame(at: 3.999)?.text)
        engine.updateSubtitleText(at: 4)
        #expect(engine.currentSubtitleText == "Second harbour signal.")
        #expect(timeline.frame(at: 4)?.formatted == nil)
        engine.updateSubtitleText(at: 6.5)
        #expect(engine.currentSubtitleText == nil)
        engine.updateSubtitleText(at: 2)
        #expect(engine.currentSubtitleText == first)
        #expect(try Data(contentsOf: file) == Data(content.utf8))
    }

    @Test func subRipBreaksKeepSpeakersSeparateInWindowedAndNativeText() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let source = """
            1
            00:00:01,250 --> 00:00:03,000
            <b>Harbor: Hold your course.<BR />Pilot: Copy that.</b>

            2
            00:00:03,500 --> 00:00:04,750
            North<br>East<bR/>South<br\t/>West &lt;br&gt;.

            3
            00:00:05,000 --> 00:00:06,000
            Keep<br class="custom"> the original words.
            """
        let file = try fixture.file("Harbor.en.srt", content: source)
        let engine = VPPlayerEngine()
        engine.currentTime = 1.25
        let prepared = try await ExternalSubtitleFileImportTransaction.prepareFile(file)
        engine.installPreparedExternalSubtitle(prepared)
        let dialogue = "Harbor: Hold your course.\nPilot: Copy that."
        let bold: [NativeWindowCaptionContent.Run] = [.init(text: dialogue, emphasis: .bold)]
        #expect(engine.currentSubtitleText == dialogue)
        #expect(engine.currentSubtitleFormatting?.dialogue == bold)
        let initial = try #require(engine.currentSubtitleFormatting ?? .plain(engine.currentSubtitleText))

        #if canImport(UIKit)
        if let output = ProcessInfo.processInfo.environment["VPSTUDIO_RESUME_GEOMETRY_OUTPUT"] {
            for (name, size) in [("regular", 26.0), ("large", 40.0)] {
                let view = ZStack {
                    Color(red: 0.20, green: 0.31, blue: 0.41)
                    NativeWindowCaptionLayer(content: initial, fontSize: size, appearance: .default,
                        topInset: 20, bottomInset: 26, videoAspectRatio: 16.0 / 9)
                }.frame(width: 720, height: 405)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                let data = try #require(renderer.uiImage?.pngData())
                try data.write(to: URL(fileURLWithPath: output).appendingPathComponent("subrip-\(name).png"))
            }
        }
        #endif

        engine.updateSubtitleText(at: 3)
        #expect(engine.currentSubtitleText == nil && engine.currentSubtitleFormatting == nil)
        engine.updateSubtitleText(at: 3.5)
        #expect(engine.currentSubtitleText == "North\nEast\nSouth\nWest <br>.")
        engine.updateSubtitleText(at: 5)
        #expect(engine.currentSubtitleText == "Keep the original words.")
        engine.updateSubtitleText(at: 2)
        #expect(engine.currentSubtitleFormatting?.dialogue == bold)
        engine.selectSubtitleTrack(-1)
        #expect(engine.currentSubtitleText == nil && engine.currentSubtitleFormatting == nil)
        #expect(try Data(contentsOf: file) == Data(source.utf8))

        let track = try NativeLoadedTextTrack(cues: prepared.timeline.cues, duration: 7, offset: 0.25,
                                              styles: prepared.timeline.styles)
        let first = try #require(track.samples.first { !$0.text.isEmpty })
        #expect(first.text == dialogue && first.dialogue == bold)
        #expect(first.start == 60_000 && first.end == 165_000)
        #expect(track.samples.contains { $0.start == 165_000 && $0.end == 195_000 && $0.text.isEmpty })
    }

    @Test func interiorSubRipBOMDoesNotSuppressTheFirstCue() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let source = "\u{FEFF}1\n00:00:01,000 --> 00:00:02,000\nFirst signal.\n\n"
            + "2\n00:00:03,000 --> 00:00:04,000\nQuiet\u{FEFF} signal.\n"
        let file = try fixture.file("Signals.en.srt", content: source)
        let prepared = try await ExternalSubtitleFileImportTransaction.prepareFile(file)
        #expect(prepared.timeline.frame(at: 1)?.text == "First signal.")
        #expect(prepared.timeline.frame(at: 3)?.text == "Quiet\u{FEFF} signal.")
        #expect(SubtitleParser.parse(content: source, format: .srt).map(\.text)
            == ["First signal.", "Quiet\u{FEFF} signal."])
    }

    @Test func rejectedFilesDoNotCommitOrDeleteTheViewersFile() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let empty = try fixture.file("empty.srt", content: "Not timed text")
        let wrong = try fixture.file("movie.txt", content: Fixture.srt)
        let link = fixture.directory.appendingPathComponent("linked.srt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: empty)
        let large = try fixture.file("large.srt", content: Fixture.srt)
        let handle = try FileHandle(forWritingTo: large)
        try handle.truncate(atOffset: UInt64(SubtitleParser.maximumInputBytes + 1))
        try handle.close()

        for (file, failure) in [(empty, ExternalSubtitlePreparationError.noVisibleCues),
                                (wrong, .unsupportedFormat), (link, .unavailableFile), (large, .tooLarge)] {
            await #expect(throws: failure) {
                try await ExternalSubtitleFileImportTransaction.validateAndCommit(file, isCurrent: { true }) { _ in
                    Issue.record("A rejected file reached the subtitle track library.")
                }
            }
            #expect(FileManager.default.fileExists(atPath: file.path))
        }
        #expect(try Data(contentsOf: empty) == Data("Not timed text".utf8))
        #expect(try Data(contentsOf: wrong) == Data(Fixture.srt.utf8))
    }

    @Test(arguments: [false, true])
    func lateImportCannotChangeAnotherSelection(cancel: Bool) async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let file = try fixture.file("delayed.srt", content: Fixture.srt)
        let prepared = try PreparedExternalSubtitle.loadLocalFile(file)
        let gate = ImportGate()
        var isCurrent = true
        var commits = 0
        let parse = Task {
            try await ExternalSubtitleFileImportTransaction.validateAndCommit(file, isCurrent: { isCurrent },
                prepare: { _ in
                    await gate.pause()
                    return prepared
                },
                commit: { _ in commits += 1 })
        }
        await gate.whenPaused()
        if cancel { parse.cancel() } else { isCurrent = false }
        await gate.resume()
        try await parse.value
        #expect(commits == 0)
        #expect(try Data(contentsOf: file) == Data(Fixture.srt.utf8))
    }

    private struct Fixture {
        let directory: URL
        static let srt = "1\n00:00:01,000 --> 00:00:04,000\nExisting caption\n"

        init() throws {
            directory = FileManager.default.temporaryDirectory.appendingPathComponent("LocalSubtitles-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }

        func file(_ name: String, content: String) throws -> URL {
            let url = directory.appendingPathComponent(name)
            try content.write(to: url, atomically: true, encoding: .utf8)
            return url
        }

        func remove() { try? FileManager.default.removeItem(at: directory) }
    }
}

private actor ImportGate {
    private var paused: CheckedContinuation<Void, Never>?
    private var waiting: CheckedContinuation<Void, Never>?

    func pause() async {
        await withCheckedContinuation { continuation in
            paused = continuation
            waiting?.resume()
            waiting = nil
        }
    }

    func whenPaused() async {
        if paused == nil { await withCheckedContinuation { waiting = $0 } }
    }

    func resume() {
        paused?.resume()
        paused = nil
    }
}
