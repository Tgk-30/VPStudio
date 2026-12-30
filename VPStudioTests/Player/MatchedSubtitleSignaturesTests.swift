import Foundation
import SwiftUI
import Testing
#if canImport(UIKit)
import UIKit
#endif
@testable import VPStudio

@MainActor
@Suite("Subtitle file signatures and declared formats")
struct MatchedSubtitleSignaturesTests {
    @Test(arguments: [SubtitleFormat.ass, .ssa])
    func scriptHeaderRecoversAnAuthoredSignAndDialogue(format: SubtitleFormat) throws {
        let header = "[Script Info]\nScriptType: \(format == .ass ? "v4.00+" : "v4.00")\nPlayResX: 1280\nPlayResY: 720\n"
        let events = format == .ass ? #"""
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
        let content = "\u{FEFF}" + (header + events).replacingOccurrences(of: "\n", with: "\r\n")
        let declared: SubtitleFormat = format == .ass ? .srt : .vtt
        let source = Subtitle(id: "fixture-track", language: "en", fileName: "Episode.en.\(declared.fileExtension)",
                              url: "", format: declared)
        let staged = try PlayerExternalSubtitleWriter.write(content: content, source: source)
        defer { try? FileManager.default.removeItem(at: staged) }
        #expect(staged.pathExtension == format.fileExtension)
        var loaded = source
        loaded.url = staged.absoluteString
        let prepared = try PreparedExternalSubtitle.load(loaded)
        #expect(prepared.subtitle.format == format && prepared.subtitle.fileName == source.fileName)
        let overlap = try #require(prepared.timeline.frame(at: 2)?.formatted)
        #expect(overlap.positioned.flatMap(\.runs) == [.init(text: "North Gate", emphasis: .italic)])
        #expect(overlap.dialogue == [.init(text: "Wait for me.")])
        #expect(prepared.timeline.frame(at: 4)?.text == "Wait for me.")
        #expect(prepared.timeline.frame(at: 1)?.text == "North Gate")
        #expect(prepared.timeline.frame(at: 5)?.text == nil)
        try capture(overlap, name: format.fileExtension)
    }

    @Test func xmlRootRecoversTheCorrectUTF16TimedTextWithoutChangingTheFile() async throws {
        let content = """
            <?xml version="1.0" encoding="UTF-16"?>
            <!-- The root uses a namespace prefix. -->
            <cap:tt xmlns:cap="http://www.w3.org/ns/ttml">
              <cap:body begin="1.250s"><cap:div><cap:p begin="1s" dur="1.5s">Follow &amp; listen<cap:br/>Keep going</cap:p></cap:div></cap:body>
            </cap:tt>
            """
        let withoutComment = content.replacingOccurrences(of: "<!-- The root uses a namespace prefix. -->", with: "")
        for (text, encoding) in [("\u{FEFF}" + content, String.Encoding.utf16LittleEndian), (withoutComment, .utf16BigEndian)] {
            let original = try #require(text.data(using: encoding))
            let url = try fixture(original, extension: "srt")
            defer { try? FileManager.default.removeItem(at: url) }
            let prepared = try PreparedExternalSubtitle.loadLocalFile(url)
            #expect(prepared.subtitle.format == .ttml && prepared.subtitle.url.isEmpty)
            #expect(prepared.timeline.frame(at: 2.249)?.text == nil)
            #expect(prepared.timeline.frame(at: 2.25)?.text == "Follow & listen\nKeep going")
            #expect(prepared.timeline.frame(at: 3.75)?.text == nil)
            #expect(try Data(contentsOf: url) == original)
        }
        let staged = try await OpenSubtitlesService(apiKey: "fixture").writeTemporarySubtitleFile(
            content: content, fileName: "Episode.srt", format: .srt)
        defer { try? FileManager.default.removeItem(at: staged) }
        #expect(staged.pathExtension == "ttml")
    }

    @Test func aNumberedSubRipCueLoadsEvenIfTheDownloadIsLabeledWebVTT() throws {
        let content = "42\n00:00:01,250 --> 00:00:03,750\n<i>A real cue.</i>\n"
        let source = Subtitle(id: "fixture-track", language: "en", fileName: "episode.vtt", url: "", format: .vtt)
        let url = try PlayerExternalSubtitleWriter.write(content: content, source: source)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(url.pathExtension == "srt")
        var loaded = source
        loaded.url = url.absoluteString
        let prepared = try PreparedExternalSubtitle.load(loaded)
        #expect(prepared.subtitle.format == .srt)
        #expect(prepared.timeline.frame(at: 2)?.formatted?.dialogue == [.init(text: "A real cue.", emphasis: .italic)])
        #expect(prepared.timeline.frame(at: 3.75)?.text == nil)
    }

    @Test func ambiguousMarkersAndNonSubtitleXMLDoNotOverrideTheLabel() throws {
        for content in [
            "[Script Info]\nScriptType: v4.00+ish\n[Events]\n",
            "<tt xmlns=\"http://example.test/wrong\"><p>http://www.w3.org/ns/ttml</p></tt>",
            "<other xmlns=\"http://www.w3.org/ns/ttml\"><tt/></other>",
            "<!DOCTYPE tt [<!ENTITY word 'Do not expand'>]><tt xmlns=\"http://www.w3.org/ns/ttml\"/>",
            "A line before a timing example\n\n00:00:01,250 --> 00:00:02,500\nDialogue",
            "00:01.250 --> 00:02.500 align:start\nA headerless VTT cue"
        ] {
            #expect(SubtitleFormat.vtt.confirmedByDecodedContent(content) == .vtt)
        }
        let signedTTML = "<tt xmlns=\"http://www.w3.org/ns/ttml\"><body><p begin=\"1s\" end=\"2s\">No</p></body></tt>"
        let url = try fixture(Data(signedTTML.utf8), extension: "txt")
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(throws: ExternalSubtitlePreparationError.unsupportedFormat) { try PreparedExternalSubtitle.loadLocalFile(url) }
    }

    private func fixture(_ data: Data, extension suffix: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension(suffix)
        try data.write(to: url)
        return url
    }

    private func capture(_ content: NativeWindowCaptionContent, name: String) throws {
        #if canImport(UIKit)
        guard let root = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_SUBTITLE_SIGNATURE_OUTPUT"] else { return }
        let folder = URL(fileURLWithPath: root, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let surface = ZStack {
            Color(red: 0.08, green: 0.15, blue: 0.23)
            NativeWindowCaptionLayer(content: content, fontSize: 24, appearance: .default,
                topInset: 28, bottomInset: 70, videoAspectRatio: 16.0 / 9)
        }.frame(width: 720, height: 405)
        let renderer = ImageRenderer(content: surface)
        renderer.scale = 2
        try #require(renderer.uiImage?.pngData()).write(to: folder.appending(path: name + ".png"))
        #endif
    }
}
