import Foundation
import Testing
#if canImport(AVFoundation)
import AVFoundation
#endif
#if canImport(UIKit)
import SwiftUI
import UIKit
#endif
@testable import VPStudio

@Suite("Imported TTML subtitles")
@MainActor
struct ExternalTTMLSubtitleTests {
    private let sidecar = """
        <?xml version="1.0" encoding="UTF-8"?>
        <tt xmlns="http://www.w3.org/ns/ttml" xmlns:clock="http://www.w3.org/ns/ttml#parameter"
            clock:frameRate="24" xml:lang="en">
          <head><metadata><note xmlns="urn:fixture">Not a caption.</note></metadata></head>
          <body begin="1s" end="8s"><div begin="2s" end="6s">
            <p begin="00:00:00:12" end="2s">Train <span>leaves shortly.</span><br/>Stand back &amp; wait.</p>
            <p begin="3000ms" dur="4s">Follow the &lt;North&gt; sign.</p>
          </div></body>
        </tt>
        """

    @Test(arguments: ["ttml", "dfxp"])
    func authoredEmphasisSurvivesTheWindowedTimelineAndNativeSchedule(_ ext: String) async throws {
        let namespace = ext == "ttml" ? "http://www.w3.org/ns/ttml" : "http://www.w3.org/2006/10/ttaf1"
        let document = """
            <tt xmlns="\(namespace)" xmlns:paint="\(namespace)#styling" xmlns:other="urn:not-styling">
              <head><styling>
                <style xml:id="shout" style="marked" paint:fontWeight="bold"/>
                <style xml:id="marked" paint:fontStyle="italic" paint:textDecoration="underline"/>
                <style xml:id="spoken" paint:fontStyle="normal" paint:textDecoration="noUnderline lineThrough"/>
              </styling><layout><style xml:id="not-a-reference" paint:fontWeight="bold"/></layout></head>
              <body><div><p begin="1s" end="4s">
                Wait <span begin="0s" end="1s" style="shout">here.</span>
                <span begin="1s" end="2s" style="shout spoken" paint:fontWeight="normal">here.</span>
                <span begin="2s" end="3s" style="shout spoken" paint:fontStyle="oblique">here.</span>
              </p><p begin="5s" end="7s" style="marked" paint:color="red">From &lt;North&gt;<br/><span
                paint:fontStyle="normal" other:fontWeight="bold" style="not-a-reference">Exit</span></p></div></body>
            </tt>
            """
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).en.\(ext)")
        try Data(document.utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let prepared = try await ExternalSubtitleFileImportTransaction.prepareFile(url)
        let timeline = prepared.timeline
        let cues = timeline.cues
        #expect(cues.map(\.startTime) == [1, 2, 3, 5])
        #expect(cues.map(\.endTime) == [2, 3, 4, 7])
        #expect(cues.map(\.text) == ["Wait here.", "Wait here.", "Wait here.", "From <North>\nExit"])
        #expect(timeline.frame(at: 7)?.text == nil)
        let lines = try #require(timeline.frame(at: 5)?.formatted?.dialogue)
        #expect(lines == [.init(text: "From <North>", emphasis: [.italic, .underline]),
                          .init(text: "\n"), .init(text: "Exit", emphasis: .underline)])
        #expect(timeline.frame(at: 4)?.text == nil)
        let third = try #require(timeline.frame(at: 3)?.formatted?.dialogue)
        #expect(third == [.init(text: "Wait "), .init(text: "here.", emphasis: [.bold, .italic])])
        #expect(timeline.frame(at: 2)?.formatted == nil)
        let first = try #require(timeline.frame(at: 1)?.formatted?.dialogue)
        #expect(first == [.init(text: "Wait "), .init(text: "here.", emphasis: [.bold, .italic, .underline])])
        #expect(timeline.frame(at: 0.999)?.text == nil)

        let native = try NativeLoadedTextTrack(cues: cues, duration: 8, offset: 0.25, styles: timeline.styles)
        let samples = native.samples.filter { !$0.text.isEmpty }
        #expect(samples.map(\.start) == [45_000, 105_000, 165_000, 285_000])
        #expect(samples.map(\.end) == [105_000, 165_000, 225_000, 405_000])
        #expect(samples.map(\.dialogue) == [first, nil, third, lines])

        #if canImport(UIKit)
        if let output = ProcessInfo.processInfo.environment["VPSTUDIO_TTML_RENDER"] {
            for (label, time) in [("styled", 1.5), ("plain", 2.5)] {
                let frame = try #require(timeline.frame(at: time))
                let content = try #require(frame.formatted ?? NativeWindowCaptionContent.plain(frame.text))
                let view = ZStack {
                    Color(red: 0.09, green: 0.24, blue: 0.39)
                    NativeWindowCaptionLayer(content: content, fontSize: 35, appearance: .default,
                        topInset: 20, bottomInset: 60, videoAspectRatio: 16.0 / 9)
                }.frame(width: 740, height: 260)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                try #require(renderer.uiImage?.pngData()).write(
                    to: URL(fileURLWithPath: output).appendingPathComponent("emphasis-\(ext)-\(label).png"))
            }
        }
        #endif
    }

    @Test func malformedStyleReferencesDoNotDiscardDialogueOrSafeInlineEmphasis() async throws {
        let xml = """
            <tt xmlns="http://www.w3.org/ns/ttml" xmlns:s="http://www.w3.org/ns/ttml#styling">
              <head><styling>
                <style xml:id="cycle-a" style="cycle-b" s:fontStyle="italic"/>
                <style xml:id="cycle-b" style="cycle-a" s:fontWeight="bold"/>
              </styling></head>
              <body><div><p begin="1s" end="2s" style="cycle-a missing"
                s:textDecoration="underline">Keep this line.</p></div></body>
            </tt>
            """
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).ttml")
        try Data(xml.utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let prepared = try await ExternalSubtitleFileImportTransaction.prepareFile(url)
        let expected = NativeWindowCaptionContent.Run(text: "Keep this line.", emphasis: .underline)
        #expect(prepared.timeline.frame(at: 1)?.formatted?.dialogue == [expected])
        #expect(prepared.timeline.frame(at: 2)?.text == nil)
    }

    @Test(arguments: ["ttml", "dfxp"])
    func aLocalTimedTextFileDrivesTheExistingWindowAndNativeSchedule(_ ext: String) async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).en.\(ext)")
        try Data(sidecar.utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let prepared = try await ExternalSubtitleFileImportTransaction.prepareFile(url)
        #expect(prepared.subtitle.language == "en" && prepared.subtitle.url.isEmpty)
        let first = try #require(prepared.timeline.cues.first)
        let second = try #require(prepared.timeline.cues.last)
        #expect(prepared.timeline.cues.count == 2)
        #expect(first.startTime == 3.5 && first.endTime == 5)
        #expect(second.startTime == 6 && second.endTime == 7)

        let engine = VPPlayerEngine()
        engine.installPreparedExternalSubtitle(prepared)
        engine.updateSubtitleText(at: 3.49)
        #expect(engine.currentSubtitleText == nil)
        engine.updateSubtitleText(at: 3.5)
        #expect(engine.currentSubtitleText == "Train leaves shortly.\nStand back & wait.")
        #if canImport(UIKit)
        if let output = ProcessInfo.processInfo.environment["VPSTUDIO_TTML_RENDER"],
           let content = NativeWindowCaptionContent.plain(engine.currentSubtitleText) {
            let view = ZStack {
                Color(red: 0.09, green: 0.24, blue: 0.39)
                NativeWindowCaptionLayer(content: content, fontSize: 35, appearance: .default,
                    topInset: 20, bottomInset: 60, videoAspectRatio: 16.0 / 9)
            }.frame(width: 740, height: 420)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            try #require(renderer.uiImage?.pngData()).write(
                to: URL(fileURLWithPath: output).appendingPathComponent("ttml-\(ext).png"))
        }
        #endif
        engine.updateSubtitleText(at: 5)
        #expect(engine.currentSubtitleText == nil)
        engine.updateSubtitleText(at: 6.75)
        #expect(engine.currentSubtitleText == "Follow the <North> sign.")
        engine.updateSubtitleText(at: 7)
        #expect(engine.currentSubtitleText == nil)
        engine.updateSubtitleText(at: 3.75)
        #expect(engine.currentSubtitleText == first.text)
        engine.selectSubtitleTrack(-1)
        #expect(engine.currentSubtitleText == nil)

        let schedule = try NativeLoadedTextTrack(cues: prepared.timeline.cues, duration: 8, offset: 0.25,
                                                 styles: prepared.timeline.styles)
        let samples = schedule.samples.filter { !$0.text.isEmpty }
        #expect(samples.map(\.text) == [first.text, second.text])
        #expect(samples.map(\.start) == [195_000, 345_000])
        #expect(samples.map(\.end) == [285_000, 405_000])
    }

    @Test func legacyNamespaceUTF16AndSequentialClockRemainExact() async throws {
        let xml = """
            <?xml version="1.0" encoding="UTF-16"?>
            <d:tt xmlns:d="http://www.w3.org/2006/10/ttaf1" xmlns:p="http://www.w3.org/2006/10/ttaf1#parameter"
                p:frameRate="30" p:frameRateMultiplier="1000 1001" p:tickRate="10">
              <d:body><d:div begin="1s" timeContainer="seq">
                <d:p dur="10t">日本語 の 字幕</d:p>
                <d:div begin="500ms">
                  <d:p dur="15f" xml:space="preserve">Café  東京</d:p>
                </d:div>
                <d:p dur="1s">Third</d:p>
              </d:div></d:body>
            </d:tt>
            """
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).ja.dfxp")
        try #require(xml.data(using: .utf16)).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let prepared = try await ExternalSubtitleFileImportTransaction.prepareFile(url)
        #expect(prepared.subtitle.format == .ttml && prepared.subtitle.language == "ja")
        let cues = prepared.timeline.cues
        #expect(cues.map(\.text) == ["日本語 の 字幕", "Café  東京", "Third"])
        try #require(cues.count == 3)
        #expect(cues[0].startTime == 1 && cues[0].endTime == 2)
        #expect(cues[1].startTime == 2.5 && abs(cues[1].endTime - 3.0005) < 1e-9)
        #expect(abs(cues[2].startTime - 3.0005) < 1e-9 && abs(cues[2].endTime - 4.0005) < 1e-9)
    }

    @Test(arguments: [
        "<!DOCTYPE tt []><tt xmlns=\"http://www.w3.org/ns/ttml\"><body><div><p end=\"1s\">DTD</p></div></body></tt>",
        "<tt xmlns=\"urn:not-ttml\"><body><div><p end=\"1s\">Foreign namespace</p></div></body></tt>",
        "<tt xmlns=\"http://www.w3.org/ns/ttml\" xmlns:parameter=\"http://www.w3.org/ns/ttml#parameter\" parameter:timeBase=\"smpte\"><body><div><p end=\"1s\">Unmapped clock</p></div></body></tt>",
        "<tt xmlns=\"http://www.w3.org/ns/ttml\"><body><div><p end=\"1s\">Earlier valid text</p><p end=\"4s\">Later <span begin=\"2s\" end=\"1s\">reversed span</span></p></div></body></tt>",
        "<tt xmlns=\"http://www.w3.org/ns/ttml\"><body><div><p end=\"4s\"><span timeContainer=\"seq\" repeatCount=\"2\"><span dur=\"1s\">Unsupported repeat</span></span></p></div></body></tt>",
        "<tt xmlns=\"http://www.w3.org/ns/ttml\"><body><div><p begin=\"1s\">Missing end</p></div></body></tt>",
        "<tt xmlns=\"http://www.w3.org/ns/ttml\"><body><div><p begin=\"00:00:01:35\" end=\"4s\">Bad frame</p></div></body></tt>"
    ])
    func unsupportedDocumentsFailBeforeReplacingTheCurrentTrack(_ xml: String) async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).ttml")
        try Data(xml.utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        var didCommit = false
        await #expect(throws: ExternalSubtitlePreparationError.unsupportedTimedText) {
            try await ExternalSubtitleFileImportTransaction.validateAndCommit(url, isCurrent: { true }) { _ in
                didCommit = true
            }
        }
        #expect(!didCommit)
        #expect(FileManager.default.fileExists(atPath: url.path))
    }

    @Test func timedTextCapsTheDepthAndCueSizeAndKeepsCaptionExtensionsDistinct() async throws {
        let start = "<tt xmlns=\"http://www.w3.org/ns/ttml\"><body><div><p end=\"1s\">"
        let end = "</p></div></body></tt>"
        for content in [
            start + String(repeating: "a", count: SubtitleParser.maximumCueTextCharacters + 1) + end,
            start + String(repeating: "<span>", count: 34) + "Nested"
                + String(repeating: "</span>", count: 34) + end
        ] {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).ttml")
            try Data(content.utf8).write(to: url)
            defer { try? FileManager.default.removeItem(at: url) }
            await #expect(throws: ExternalSubtitlePreparationError.tooLarge) {
                _ = try await ExternalSubtitleFileImportTransaction.prepareFile(url)
            }
        }
        #expect(SubtitleFormat.parse(from: "director.en.DFXP") == .ttml)
        #expect(SubtitleFormat.parse(from: "director.en.itt") == .unknown)
    }

    #if os(visionOS) && targetEnvironment(simulator)
    @Test(.enabled(if: ProcessInfo.processInfo.environment["VPSTUDIO_TTML_VIDEO"] != nil))
    func nativeLoadedEndpointServesTheImportedDialogueAndSafeLiteralText() async throws {
        let video = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["VPSTUDIO_TTML_VIDEO"]))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).en.ttml")
        try Data(sidecar.utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let prepared = try await ExternalSubtitleFileImportTransaction.prepareFile(url)
        let stream = Fixtures.stream(url: video.absoluteString, fileName: video.lastPathComponent)
        let session = try NativeMediaVODSession(stream: stream)
        defer { session.stop() }
        _ = try await session.start(preparingSourceTime: 3.75)
        let source = NativeLoadedSubtitleHLS.Source(id: 61, name: "Imported TTML", language: "en", offset: 0.25,
            cues: prepared.timeline.cues, styles: prepared.timeline.styles)
        let (root, server, choices) = try await session.loadedSubtitleEndpoint(sources: [source], requiredID: 61, sourceTime: 3.75)
        defer { server.stop() }
        let choice = try #require(choices.first)
        let playlist = root.deletingLastPathComponent().appendingPathComponent("t\(choice.track)/index.m3u8")
        let (playlistBytes, response) = try await URLSession.shared.data(from: playlist)
        try #require((response as? HTTPURLResponse)?.statusCode == 200)
        let segments = String(decoding: playlistBytes, as: UTF8.self).split(separator: "\n").filter { $0.hasSuffix(".vtt") }
        try #require(segments.count >= 3)
        var delivered: [String] = []
        for (index, name) in segments.enumerated() {
            let (bytes, response) = try await URLSession.shared.data(from: playlist.deletingLastPathComponent().appendingPathComponent(String(name)))
            #expect((response as? HTTPURLResponse)?.statusCode == 200)
            delivered.append(String(decoding: bytes, as: UTF8.self))
            if let output = ProcessInfo.processInfo.environment["VPSTUDIO_TTML_RENDER"] {
                try bytes.write(to: URL(fileURLWithPath: output).appendingPathComponent("native-ttml-\(index).vtt"))
            }
        }
        // On-demand native captions refresh inside a visible cue. Check the
        // union (with duplicates across segment seams), not one unsplit line.
        let text = delivered.joined(separator: "\n")
        let windows = Set(text.split(separator: "\n").filter { $0.contains(" --> ") }.map(String.init))
        #expect(windows == [
            "00:00:03.250 --> 00:00:03.750", "00:00:03.750 --> 00:00:04.250", "00:00:04.250 --> 00:00:04.750",
            "00:00:05.750 --> 00:00:06.250", "00:00:06.250 --> 00:00:06.750"
        ])
        #expect(delivered.filter { $0.contains("00:00:03.750 --> 00:00:04.250\nTrain leaves shortly.\nStand back &amp; wait.") }.count == 2)
        #expect(delivered.filter { $0.contains("00:00:05.750 --> 00:00:06.250\nFollow the &lt;North&gt; sign.") }.count == 2)
        #expect(!text.contains("Not a caption."))
        let catalog = try await AVURLAsset(url: root).loadMediaSelectionGroup(for: .legible)
        #expect(catalog?.options.contains { $0.extendedLanguageTag?.hasPrefix("en") == true } == true)
        await session.shutdown()
        #expect(session.snapshot.stopped && session.snapshot.activeJobs == 0)
    }
    #endif
}
