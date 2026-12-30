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

@Suite("Loaded WebVTT formatting")
@MainActor
struct ExternalWebVTTCaptionsTests {
    @Test func sidecarStylesKeepSignedAndSpokenEmphasisWithoutChangingTheCaptionClock() async throws {
        let source = """
            WEBVTT

            STYLE
            ::cue(.sign) {
              font-style: italic;
              text-decoration: underline;
              font-size: 400%;
              color: red;
              background-image: url(https://captions.example.test/ignored);
            }

            NOTE The two cues still share the same media clock.

            STYLE
            ::cue(.spoken) { font-weight: 700 }

            00:00.250 --> 00:01.750 line:12.5%,start
            <c.sign>North Gate</c>

            00:00.750 --> 00:02.000
            <c.spoken>Wait for me.</c>
            """
        let url = try file(source.replacingOccurrences(of: "\n", with: "\r\n"), extension: "vtt")
        defer { try? FileManager.default.removeItem(at: url) }
        let prepared = try await ExternalSubtitleFileImportTransaction.prepareFile(url)
        let clock = VPPlayerEngine()
        clock.installPreparedExternalSubtitle(prepared)
        clock.updateSubtitleText(at: 1)
        let frame = try #require(clock.currentSubtitleFormatting)
        #if canImport(UIKit)
        if let output = ProcessInfo.processInfo.environment["VPSTUDIO_SIDECAR_STYLE_RENDER"] {
            for (label, size) in [("regular", 27.0), ("large", 40.0)] {
                let view = ZStack {
                    Color(red: 0.12, green: 0.23, blue: 0.34)
                    NativeWindowCaptionLayer(content: frame, fontSize: size, appearance: .default,
                        topInset: 24, bottomInset: 88, videoAspectRatio: 16.0 / 9)
                }.frame(width: 640, height: 360)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                let image = try #require(renderer.uiImage)
                #expect(image.cgImage?.width == 1_280 && image.cgImage?.height == 720)
                try #require(image.pngData()).write(to: URL(fileURLWithPath: output).appendingPathComponent("sidecar-\(label).png"))
            }
        }
        #endif
        try #require(frame.dialogue.map(\.emphasis) == [.bold])
        #expect(frame.positioned.first?.runs == [.init(text: "North Gate", emphasis: [.italic, .underline])])
        #expect(frame.positioned.first?.placement.webVTTSettings.hasPrefix("line:12.50000%") == true)
        #expect(clock.currentSubtitleText == "North Gate\nWait for me.")
        clock.updateSubtitleText(at: 2)
        #expect(clock.currentSubtitleText == nil && clock.currentSubtitleFormatting == nil)
        clock.updateSubtitleText(at: 0.25)
        #expect(clock.currentSubtitleText == "North Gate")
        #expect(clock.currentSubtitleFormatting?.positioned.first?.runs.first?.emphasis == [.italic, .underline])

        let timeline = prepared.timeline
        let trackSource = NativeLoadedSubtitleHLS.Source(id: 17, name: "Signs and speech", language: "en", offset: 0.125,
            cues: timeline.cues, styles: timeline.styles)
        let rendition = try NativeLoadedSubtitleHLS(plan: SubRipAlignmentImportTests.videoOnlyPlan(), sources: [trackSource],
            requiredID: 17, sourceTime: 0)
        let track = try #require(rendition.choices.first?.track)
        let bytes = try #require(try rendition.response(.subtitle(track: track, sequence: 0)))
        let vtt = String(decoding: bytes, as: UTF8.self)
        #expect(vtt.contains("00:00:00.125 --> 00:00:00.625 line:12.50000%"))
        #expect(vtt.contains("<i><u>North Gate</u></i>"))
        #expect(vtt.contains("<b>Wait for me.</b>"))
        #expect(!vtt.contains("::cue") && !vtt.contains("400%") && !vtt.contains("captions.example.test"))
    }

    @Test func lateMalformedAndOversizedSidecarStylesNeverEraseDialogue() throws {
        let sources = [
            "WEBVTT\n\n00:00.000 --> 00:01.000\nFirst\n\nSTYLE\n::cue { font-weight: bold }\n\n00:01.000 --> 00:02.000\nSecond",
            "WEBVTT\n\nSTYLE\n::cue { font-weight: bold } -->\n\n00:01.000 --> 00:02.000\nSecond",
            "WEBVTT\n\nSTYLE\n::cue { font-weight: bold } /*\(String(repeating: "X", count: 65_536))*/\n\n00:01.000 --> 00:02.000\nSecond"
        ]
        for source in sources {
            let item = Subtitle(id: "bad-style", language: "en", fileName: "fixture.vtt", url: "", format: .vtt)
            let prepared = try PreparedExternalSubtitle.parseBody(Data(source.utf8), source: item)
            let frame = try #require(prepared.timeline.frame(at: 1.5))
            #expect(frame.text == "Second")
            #expect(frame.formatted == nil)
        }
    }

    private let positionedSidecar = """
        WEBVTT

        00:01.250 --> 00:04.750 position:12.8%,line-left align:left line:12.5%,start
        <i>North Gate</i>

        00:01.650 --> 00:03.250 line:16% position:90%,line-right align:right
        <i>North Gate</i>

        00:01.650 --> 00:03.250
        <b>Wait for me.</b>

        00:04.750 --> 00:05.250 line:42%
        <i>North Gate</i>

        00:05.750 --> 00:06.250 line:42% region:unknown
        Back at the station.
        """

    @Test func loadedSignsStaySeparateFromSimultaneousDialogue() async throws {
        let url = try file(positionedSidecar, extension: "vtt")
        defer { try? FileManager.default.removeItem(at: url) }
        let prepared = try await ExternalSubtitleFileImportTransaction.prepareFile(url)
        let engine = VPPlayerEngine()
        engine.installPreparedExternalSubtitle(prepared)
        engine.updateSubtitleText(at: 2)
        let content = try #require(engine.currentSubtitleFormatting)
        #if canImport(UIKit)
        if let output = ProcessInfo.processInfo.environment["VPSTUDIO_VTT_POSITION_OUTPUT"] {
            for (name, size, bottomInset) in [("wide", 25.0, 38.0), ("large-controls", 37.0, 105.0)] {
                let view = ZStack {
                    Color(red: 0.10, green: 0.28, blue: 0.40)
                    NativeWindowCaptionLayer(content: content, fontSize: size, appearance: .default,
                        topInset: 25, bottomInset: bottomInset, videoAspectRatio: 16.0 / 9)
                }.frame(width: 760, height: 480)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                let data = try #require(renderer.uiImage?.pngData())
                try data.write(to: URL(fileURLWithPath: output).appendingPathComponent("signs-\(name).png"))
            }
        }
        #endif
        #expect(content.positioned.count == 2)
        #expect(content.dialogue.map(\.text).joined() == "Wait for me.")
        #expect(content.positioned.flatMap(\.runs).map(\.text) == ["North Gate", "North Gate"])
        #expect(engine.currentSubtitleText == "North Gate\nNorth Gate\nWait for me.")
        engine.updateSubtitleText(at: 5.5)
        #expect(engine.currentSubtitleFormatting == nil && engine.currentSubtitleText == nil)
        engine.updateSubtitleText(at: 5.9)
        #expect((engine.currentSubtitleFormatting?.positioned ?? []).isEmpty)
        #expect(engine.currentSubtitleText == "Back at the station.")
        engine.selectSubtitleTrack(-1)
        #expect(engine.currentSubtitleFormatting == nil && engine.currentSubtitleText == nil)
    }

    #if canImport(UIKit)
    @Test(arguments: [24.0, 42.0])
    func compatibilityLoaderDrawsSignsAtTheirAnchorsAndKeepsDialogueOutOfTheDock(fontSize: Double) async throws {
        let url = try file(positionedSidecar, extension: "vtt")
        defer { try? FileManager.default.removeItem(at: url) }
        let prepared = try await ExternalSubtitleFileImportTransaction.prepareFile(url)
        let engine = VPPlayerEngine()
        engine.installPreparedExternalSubtitle(prepared)
        let output = ProcessInfo.processInfo.environment["VPSTUDIO_COMPATIBILITY_CAPTION_OUTPUT"]
        func render(at time: TimeInterval, name: String) throws -> CGImage {
            engine.updateSubtitleText(at: time)
            let overlay = CompatibilityLoadedSubtitleOverlay(text: engine.currentSubtitleText,
                formatting: engine.currentSubtitleFormatting, fontSize: fontSize, appearance: .default,
                topInset: 55, bottomInset: 108, videoAspectRatio: 16.0 / 9, fillsVideoSurface: false,
                onChangeFontSize: { _ in }, onTap: {})
            let view = ZStack { Color.white; overlay }.frame(width: 760, height: 480)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 1
            let image = try #require(renderer.cgImage)
            if let output {
                try #require(renderer.uiImage?.pngData()).write(to: URL(fileURLWithPath: output)
                    .appendingPathComponent("\(name)-\(Int(fontSize)).png"))
            }
            return image
        }

        // Two visually identical signs must occupy separate anchored boxes.
        // Bottom-center OCR alone cannot establish that the signs did not
        // get folded into the dialogue after import.
        let image = try render(at: 2, name: "active")
        let left = try darkRows(in: image, columns: 125..<180)
        let right = try darkRows(in: image, columns: 570..<625)
        let center = try darkRows(in: image, columns: 346..<414)
        #expect(!left.isEmpty && !right.isEmpty, "Each sign needs its own side of the picture.")
        #expect(!center.isEmpty)
        #expect((left.last ?? 480) < (center.first ?? 0))
        #expect((right.last ?? 480) < (center.first ?? 0))
        #expect(((left + right + center).max() ?? 480) < 480 - 108)

        let gap = try render(at: 5.5, name: "gap")
        #expect(try darkRows(in: gap, columns: 0..<760).isEmpty)
        let returned = try render(at: 2, name: "backward")
        #expect(try darkRows(in: returned, columns: 0..<760) == darkRows(in: image, columns: 0..<760))
        engine.selectSubtitleTrack(-1)
        let cleared = try render(at: 2, name: "off")
        #expect(try darkRows(in: cleared, columns: 0..<760).isEmpty)
    }

    private func darkRows(in image: CGImage, columns: Range<Int>) throws -> [Int] {
        let context = try #require(CGContext(data: nil, width: image.width, height: image.height,
            bitsPerComponent: 8, bytesPerRow: image.width, space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let data = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        return (0..<image.height).filter { row in
            columns.count { data[row * context.bytesPerRow + $0] < 160 } >= 9
        }
    }

    @Test(arguments: [false, true])
    func logicalCueAnchorsRenderOnBothWindowSurfaces(compatibility: Bool) async throws {
        let url = try file("""
            WEBVTT

            00:01.000 --> 00:03.000 line:12%,start position:15%,line-left size:40% align:start
            <b>North Gate</b>

            00:04.000 --> 00:06.000 line:12%,start position:15%,line-left size:40% align:start
            <b>المحطة</b>
            """, extension: "vtt")
        defer { try? FileManager.default.removeItem(at: url) }
        let prepared = try await ExternalSubtitleFileImportTransaction.prepareFile(url)
        for (name, time, expected, preferred, other) in [
            ("english", 2.0, "North Gate", 108..<145, 370..<393),
            ("arabic", 5.0, "المحطة", 370..<393, 108..<145)
        ] {
            let frame = try #require(prepared.timeline.frame(at: time))
            #expect(frame.text == expected)
            let content = try #require(frame.formatted ?? .plain(frame.text))
            let overlay = ZStack {
                Color.white
                if compatibility {
                    CompatibilityLoadedSubtitleOverlay(text: frame.text, formatting: content, fontSize: 28,
                        appearance: .default, topInset: 24, bottomInset: 48, videoAspectRatio: 16.0 / 9,
                        fillsVideoSurface: false, onChangeFontSize: { _ in }, onTap: {})
                } else {
                    NativeWindowCaptionLayer(content: content, fontSize: 28, appearance: .default,
                        topInset: 24, bottomInset: 48, videoAspectRatio: 16.0 / 9)
                }
            }.frame(width: 720, height: 405)
            let renderer = ImageRenderer(content: overlay)
            let image = try #require(renderer.cgImage)
            if let output = ProcessInfo.processInfo.environment["VPSTUDIO_VTT_LOGICAL_OUTPUT"] {
                let file = URL(fileURLWithPath: output).appendingPathComponent("\(compatibility ? "loaded" : "native")-\(name).png")
                try #require(renderer.uiImage?.pngData()).write(to: file)
            }
            #expect(content.positioned.count == 1)
            #expect(content.positioned.first?.placement.textAlignment == (name == "arabic" ? .last : .first))
            let preferredRows = try darkRows(in: image, columns: preferred)
            let otherRows = try darkRows(in: image, columns: other)
            #expect(preferredRows.first.map { (45...56).contains($0) } == true)
            #expect(otherRows.isEmpty)
        }
    }
    #endif

    #if !VPSTUDIO_VTT_POSITION_BEFORE
    @Test(arguments: ["line:-1", "line:101%", "line:1e1%", "line:12% line:30%",
                     "line:15% vertical:rl", "line:5% size:0%", "line:5% size:1e1%", "line:5% size:20% size:40%",
                     "line:4% position:20%,line-left align:unknown", "line:10% position:abc"])
    func unsafeOrUnmappedPositionKeepsPlainDialogue(_ settings: String) {
        #expect(NativeWindowCaptionContent.Placement.sidecarSettings(settings) == nil)
    }

    @Test func logicalPositionUsesTheCueTextNotItsSpeakerOrIsolatedWords() async throws {
        let url = try file("""
            WEBVTT

            00:01.000 --> 00:02.000 line:12% align:start
            <v Ann>12: مرحبًا</v>

            00:02.000 --> 00:03.000 line:12% align:end
            \u{2066}Platform 5\u{2069} תחנה

            00:03.000 --> 00:04.000 line:12% position:30%,center align:start
            &rlm;12: platform

            00:04.000 --> 00:05.000 line:12% align:end
            <ruby>Gate<rt>باب</rt></ruby>
            """, extension: "vtt")
        defer { try? FileManager.default.removeItem(at: url) }
        let prepared = try await ExternalSubtitleFileImportTransaction.prepareFile(url)
        for (index, expected) in [(0, "right"), (1, "left"), (2, "right"), (3, "right")] {
            let cue = try #require(prepared.timeline.cues.first { $0.id == index + 1 })
            let placement = try #require(prepared.timeline.styles[cue.id]?.placement)
            #expect(placement.x == (index == 2 ? 0.30 : 0.50))
            #expect(placement.horizontal == (index == 2 ? .center : expected == "right" ? .last : .first))
            #expect(placement.textAlignment == (expected == "right" ? .last : .first))
        }
    }

    @Test func importedCueBoxKeepsWidthAndIndependentAlignmentThroughNativeScheduling() async throws {
        let sidecar = """
        WEBVTT

        00:01.500 --> 00:03.250 size:36.5% align:right position:12%,line-left line:15%,start
        <b>North Gate</b>

        00:02.000 --> 00:02.750
        Wait here.
        """
        let url = try file(sidecar, extension: "vtt")
        defer { try? FileManager.default.removeItem(at: url) }
        let prepared = try await ExternalSubtitleFileImportTransaction.prepareFile(url)
        let cue = try #require(prepared.timeline.cues.first)
        let style = try #require(prepared.timeline.styles[cue.id])
        let box = try #require(style.placement)
        #expect(box.x == 0.12 && box.y == 0.15 && box.width == 0.365)
        #expect(box.horizontal == .first && box.textAlignment == .last)
        let authored = "line:15.00000%,start position:12.00000%,line-left size:36.50000% align:right"
        #expect(box.webVTTSettings == authored)
        #expect(NativeWindowCaptionContent.Placement(settings: authored) == box)
        #expect(NativeWindowCaptionContent.Placement.sidecarSettings("line:20% size:60%")
            == "line:20%,start position:50%,center size:60% align:center")
        let schedule = try NativeLoadedTextTrack(cues: prepared.timeline.cues, duration: 6, offset: 0.25,
            styles: prepared.timeline.styles)
        // A positive offset advances subtitle presentation relative to video.
        let sample = try #require(schedule.samples.first { $0.start == 105_000 })
        #expect(sample.dialogue?.map(\.text).joined() == "Wait here.")
        #expect(sample.positioned.first?.placement == box)
        #expect(sample.positioned.first?.runs == [.init(text: "North Gate", emphasis: .bold)])
    }

    #if os(visionOS) && targetEnvironment(simulator)
    @Test(.enabled(if: ProcessInfo.processInfo.environment["VPSTUDIO_VTT_POSITION_VIDEO"] != nil))
    func nativeRenditionCarriesBothSignsAndDialogueAcrossSegments() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["VPSTUDIO_VTT_POSITION_VIDEO"])
        let video = URL(fileURLWithPath: path)
        let subtitle = try file(positionedSidecar, extension: "vtt")
        defer { try? FileManager.default.removeItem(at: subtitle) }
        let prepared = try await ExternalSubtitleFileImportTransaction.prepareFile(subtitle)
        let schedule = try NativeLoadedTextTrack(cues: prepared.timeline.cues, duration: 7, offset: 0.25,
                                                styles: prepared.timeline.styles)
        let former = try #require(schedule.samples.first { $0.start == 180_000 })
        let moved = try #require(schedule.samples.first { $0.start == 270_000 })
        #expect(former.text == moved.text && former.positioned != moved.positioned)
        // The direct-file tx3g alternative still writes the complete words.
        // It cannot faithfully lay out multiple simultaneous boxes.
        let local = try await schedule.write(in: FileManager.default.temporaryDirectory, languageTag: "en")
        let tracks = try await AVURLAsset(url: local.url).loadTracks(withMediaType: .subtitle)
        #expect(tracks.count == 1)

        let stream = Fixtures.stream(url: video.absoluteString, fileName: video.lastPathComponent)
        let session = try NativeMediaVODSession(stream: stream)
        defer { session.stop() }
        _ = try await session.start(preparingSourceTime: 2.25)
        let source = NativeLoadedSubtitleHLS.Source(id: 51, name: "Signed dialogue", language: "en", offset: 0.25,
            cues: prepared.timeline.cues, styles: prepared.timeline.styles)
        let (root, server, choices) = try await session.loadedSubtitleEndpoint(sources: [source], requiredID: 51, sourceTime: 2.25)
        defer { server.stop() }
        let choice = try #require(choices.first)
        let playlist = root.deletingLastPathComponent().appendingPathComponent("t\(choice.track)/index.m3u8")
        let (live, playlistResponse) = try await URLSession.shared.data(from: playlist)
        try #require((playlistResponse as? HTTPURLResponse)?.statusCode == 200)
        let paths = String(decoding: live, as: UTF8.self).split(separator: "\n").filter { $0.hasSuffix(".vtt") }
        try #require(paths.count > 1)
        var segments: [String] = []
        for (index, name) in paths.enumerated() {
            let (bytes, response) = try await URLSession.shared.data(from: playlist.deletingLastPathComponent().appendingPathComponent(String(name)))
            #expect((response as? HTTPURLResponse)?.statusCode == 200)
            let text = String(decoding: bytes, as: UTF8.self)
            let lines = text.components(separatedBy: "\n")
            let timeLines = lines.indices.filter { lines[$0].contains(" --> ") }
            let starts = timeLines.map { String(lines[$0].prefix(12)) }
            #expect(starts == starts.sorted())
            #expect(Set(timeLines.map { lines[$0 - 1] }).count == timeLines.count)
            if let output = ProcessInfo.processInfo.environment["VPSTUDIO_VTT_POSITION_OUTPUT"] {
                try bytes.write(to: URL(fileURLWithPath: output).appendingPathComponent("signs-segment-\(index).vtt"))
            }
            segments.append(text)
        }
        let firstAnchor = "line:12.50000%,start position:12.80000%,line-left align:left"
        let secondAnchor = "line:16.00000%,start position:90.00000%,line-right align:right"
        #expect(segments.filter { $0.contains(firstAnchor + "\n<i>North Gate</i>") }.count > 1)
        #expect(segments.contains { $0.contains(secondAnchor + "\n<i>North Gate</i>") && $0.contains("<b>Wait for me.</b>") })
        #expect(segments.contains { $0.contains("line:42.00000%,start position:50.00000%,center align:center\n<i>North Gate</i>") })
        #expect(segments.contains { $0.contains("Back at the station.") })
        #expect(!segments.joined().contains("region:unknown"))
        let group = try await AVURLAsset(url: root).loadMediaSelectionGroup(for: .legible)
        #expect(group?.options.contains(where: { $0.extendedLanguageTag?.hasPrefix("en") == true }) == true)
        await session.shutdown()
        #expect(session.snapshot.stopped && session.snapshot.activeJobs == 0)
    }
    #endif
    #endif

    private var rubyFile: String {
        """
        WEBVTT

        00:01.750 --> 00:05.125
        <i><ruby.sign>東<rt>とう</rt>京<rt>きょう</ruby></i>へ。 Take the <ruby>express<rt>rapid &amp; direct</rt></ruby>.

        00:05.750 --> 00:06.250
        Arrival confirmed.
        """
    }

    @Test func rubyReadingsDoNotBecomeExtraSpokenDialogue() {
        let parsed = SubtitleParser.parseVTT(rubyFile)
        #expect(parsed.first?.text == "東京へ。 Take the express.")
        #expect(parsed.first?.startTime == 1.75 && parsed.first?.endTime == 5.125)
        #expect(parsed.last?.text == "Arrival confirmed.")
    }

    @Test(arguments: [
        ("<rt>Keep these words.</rt>", "Keep these words."),
        ("<ruby>Base<rt>Do not lose later dialogue.</rt> Still talking", "BaseDo not lose later dialogue. Still talking"),
        ("&lt;ruby&gt; marks an example &lt;/ruby&gt;", "<ruby> marks an example </ruby>"),
        ("<ruby>字<rt>じ</rt>   </ruby>", "字")
    ])
    func malformedRubyAndEscapedMarkupKeepTheirVisibleWords(payload: String, expected: String) {
        let cues = SubtitleParser.parseVTT("WEBVTT\n\n00:01.000 --> 00:02.000\n\(payload)\n")
        #expect(cues.first?.text == expected)
    }

    #if !VPSTUDIO_RUBY_BEFORE
    @Test func actualImportedRubySurvivesWindowSeekGapAndPortableSchedule() async throws {
        let url = try file(rubyFile, extension: "vtt")
        defer { try? FileManager.default.removeItem(at: url) }
        let prepared = try await ExternalSubtitleFileImportTransaction.prepareFile(url)
        let engine = VPPlayerEngine()
        engine.installPreparedExternalSubtitle(prepared)
        engine.updateSubtitleText(at: 3.75)
        #expect(engine.currentSubtitleText == "東京へ。 Take the express.")
        let formatting = try #require(engine.currentSubtitleFormatting)
        let readings = formatting.dialogue.filter { $0.rubyReading != nil }
        #expect(readings.map(\.text) == ["東", "京", "express"])
        #expect(readings.compactMap(\.rubyReading) == ["とう", "きょう", "rapid & direct"])
        #expect(readings.map(\.emphasis) == [.italic, .italic, []])
        #if canImport(UIKit)
        let styled = NativeWindowCaptionLayer.styledText(formatting.dialogue, fontSize: 30)
        #expect(String(styled.characters) == "東 (とう)京 (きょう)へ。 Take the express (rapid & direct).")
        if let output = ProcessInfo.processInfo.environment["VPSTUDIO_RUBY_CAPTION_OUTPUT"] {
            for (name, size) in [("standard", 26.0), ("larger", 40.0)] {
                let view = ZStack {
                    Color(red: 0.12, green: 0.28, blue: 0.40)
                    NativeWindowCaptionLayer(content: formatting, fontSize: size, appearance: .default,
                        topInset: 16, bottomInset: 35, videoAspectRatio: 16.0 / 9)
                }.frame(width: 750, height: 421.875)
                let png = try #require(ImageRenderer(content: view).uiImage?.pngData())
                try png.write(to: URL(fileURLWithPath: output).appendingPathComponent("ruby-\(name).png"))
            }
        }
        #endif
        let schedule = try NativeLoadedTextTrack(cues: prepared.timeline.cues, duration: 7, offset: 0.25,
                                                 styles: prepared.timeline.styles)
        let sample = try #require(schedule.samples.first { $0.text == "東京へ。 Take the express." })
        #expect(sample.start == 90_000 && sample.end == 292_500)
        #expect(sample.dialogue == formatting.dialogue)
        engine.updateSubtitleText(at: 5.125)
        #expect(engine.currentSubtitleText == nil && engine.currentSubtitleFormatting == nil)
        engine.updateSubtitleText(at: 1.75)
        #expect(engine.currentSubtitleFormatting == formatting)
        engine.selectSubtitleTrack(-1)
        #expect(engine.currentSubtitleText == nil && engine.currentSubtitleFormatting == nil)
    }

    #if os(visionOS) && targetEnvironment(simulator)
    @Test(.enabled(if: ProcessInfo.processInfo.environment["VPSTUDIO_RUBY_VIDEO_FIXTURE"] != nil))
    func audioFreeNativeEndpointServesRubyAcrossSegmentSeams() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["VPSTUDIO_RUBY_VIDEO_FIXTURE"])
        let video = URL(fileURLWithPath: path)
        let subtitle = try file(rubyFile, extension: "vtt")
        defer { try? FileManager.default.removeItem(at: subtitle) }
        let prepared = try await ExternalSubtitleFileImportTransaction.prepareFile(subtitle)
        let stream = Fixtures.stream(url: video.absoluteString, fileName: video.lastPathComponent)
        let session = try NativeMediaVODSession(stream: stream)
        defer { session.stop() }
        _ = try await session.start(preparingSourceTime: 2.25)
        let source = NativeLoadedSubtitleHLS.Source(id: 41, name: "Reading notes", language: "ja", offset: 0.25,
            cues: prepared.timeline.cues, styles: prepared.timeline.styles)
        let (root, server, choices) = try await session.loadedSubtitleEndpoint(sources: [source], requiredID: 41, sourceTime: 2.25)
        defer { server.stop() }
        let choice = try #require(choices.first)
        let folder = root.deletingLastPathComponent()
        let url = folder.appendingPathComponent("t\(choice.track)/index.m3u8")
        let (playlist, headers) = try await URLSession.shared.data(from: url)
        try #require((headers as? HTTPURLResponse)?.statusCode == 200)
        let paths = String(decoding: playlist, as: UTF8.self).split(separator: "\n").filter { $0.hasSuffix(".vtt") }
        try #require(paths.count > 1)
        let payload = "<i><ruby>東<rt>とう</rt></ruby></i><i><ruby>京<rt>きょう</rt></ruby></i>へ。 Take the <ruby>express<rt>rapid &amp; direct</rt></ruby>."
        var segments: [String] = []
        for (index, name) in paths.enumerated() {
            let (bytes, response) = try await URLSession.shared.data(from: url.deletingLastPathComponent().appendingPathComponent(String(name)))
            #expect((response as? HTTPURLResponse)?.statusCode == 200)
            let text = String(decoding: bytes, as: UTF8.self)
            if let output = ProcessInfo.processInfo.environment["VPSTUDIO_RUBY_CAPTION_OUTPUT"] {
                try bytes.write(to: URL(fileURLWithPath: output).appendingPathComponent("ruby-segment-\(index).vtt"))
            }
            segments.append(text)
        }
        #expect(segments.filter { $0.contains(payload) }.count > 1)
        #expect(segments.contains { $0.contains("Arrival confirmed.") })
        #expect(!segments.joined().contains("東京とうきょう") && !segments.joined().contains("<ruby.sign>"))
        let asset = AVURLAsset(url: root)
        let group = try await asset.loadMediaSelectionGroup(for: .legible)
        #expect(group?.options.contains(where: { $0.extendedLanguageTag?.hasPrefix("ja") == true }) == true)
        await session.shutdown()
        #expect(session.snapshot.stopped && session.snapshot.activeJobs == 0)
    }
    #endif
    #endif

    @Test func classAndLanguageSpansKeepEmphasisInTheLoadedTrack() async throws {
        let url = try file("""
            WEBVTT

            STYLE
            ::cue(.cyan) { color: cyan }

            00:01.000 --> 00:02.000
            <v Crew><c.cyan.message><i>Wait</i> &amp; <lang.fr fr-CA><b>écoutez</b></lang>.</c></v>

            00:02.500 --> 00:03.000
            <lang ja><c><u>静かな夜</u></c></lang>
            """, extension: "vtt")
        defer { try? FileManager.default.removeItem(at: url) }
        let prepared = try await ExternalSubtitleFileImportTransaction.prepareFile(url)
        let engine = VPPlayerEngine()
        engine.installPreparedExternalSubtitle(prepared)
        engine.updateSubtitleText(at: 2.6)
        #expect(engine.currentSubtitleText == "静かな夜")
        #expect(engine.currentSubtitleFormatting?.dialogue.first?.emphasis == .underline)
        engine.updateSubtitleText(at: 2.1)
        #expect(engine.currentSubtitleText == nil)
        engine.updateSubtitleText(at: 1.25)
        #expect(engine.currentSubtitleText == "Crew: Wait & écoutez.")
        #expect(engine.currentSubtitleFormatting?.dialogue.map(\.text) == ["Crew: ", "Wait", " & ", "écoutez", "."])
        #expect(engine.currentSubtitleFormatting?.dialogue.map(\.emphasis) == [[], .italic, [], .bold, []])

        #if canImport(UIKit)
        if let output = ProcessInfo.processInfo.environment["VPSTUDIO_RESUME_GEOMETRY_OUTPUT"],
           let content = engine.currentSubtitleFormatting ?? .plain(engine.currentSubtitleText) {
            for (label, size) in [("regular", 26.0), ("large", 40.0)] {
                let view = ZStack {
                    Color(red: 0.20, green: 0.31, blue: 0.41)
                    NativeWindowCaptionLayer(content: content, fontSize: size, appearance: .default,
                        topInset: 20, bottomInset: 35, videoAspectRatio: 16.0 / 9)
                }.frame(width: 620, height: 348.75)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                let data = try #require(renderer.uiImage?.pngData())
                try data.write(to: URL(fileURLWithPath: output).appendingPathComponent("\(label).png"))
            }
        }
        #endif

        let schedule = try NativeLoadedTextTrack(cues: prepared.timeline.cues, duration: 4, offset: 0.1,
                                                styles: prepared.timeline.styles)
        let sample = try #require(schedule.samples.first { $0.text == "Crew: Wait & écoutez." })
        #expect(sample.start == 54_000 && sample.end == 114_000)
        #expect(sample.dialogue?.map(\.emphasis) == [[], .italic, [], .bold, []])
        engine.selectSubtitleTrack(-1)
        #expect(engine.currentSubtitleFormatting == nil && engine.currentSubtitleText == nil)
    }

    @Test(arguments: [
        "<c.bad..class><b>Keep the words.</b></c>",
        "<lang><b>Keep the words.</b></lang>",
        "<c><lang en><b>Keep the words.</b></c></lang>",
        String(repeating: "<c>", count: 40) + "<b>Keep the words.</b>" + String(repeating: "</c>", count: 40)
    ])
    func badContainersCanFallBackToPlainTextWithoutUsingTheirStyle(_ payload: String) async throws {
        let url = try file("WEBVTT\n\n00:01.000 --> 00:02.000\n\(payload)", extension: "vtt")
        defer { try? FileManager.default.removeItem(at: url) }
        let prepared = try await ExternalSubtitleFileImportTransaction.prepareFile(url)
        #expect(prepared.timeline.cues.map(\.text) == ["Keep the words."])
        #expect(prepared.timeline.styles.isEmpty)
    }

    @Test func labeledSpeakersStayReadableAndKeepAuthoredEmphasisThroughASeek() async throws {
        let url = try file("""
            WEBVTT

            00:01.000 --> 00:02.000
            <v.cast Cast &amp; Crew><i>Hello.</i></v><v Guest><b>Welcome.</b></v>

            00:02.250 --> 00:03.000
            <v Narrator><u>The lights dim.</u>

            00:03.500 --> 00:04.000
            <voice Unknown>Only dialogue</voice>
            """, extension: "vtt")
        defer { try? FileManager.default.removeItem(at: url) }
        let prepared = try await ExternalSubtitleFileImportTransaction.prepareFile(url)
        #expect(prepared.timeline.cues.map(\.text) == [
            "Cast & Crew: Hello.\nGuest: Welcome.", "Narrator: The lights dim.", "Only dialogue"
        ])
        let engine = VPPlayerEngine()
        engine.installPreparedExternalSubtitle(prepared)
        engine.updateSubtitleText(at: 2.25)
        #expect(engine.currentSubtitleFormatting?.dialogue.map(\.emphasis) == [[], .underline])
        engine.updateSubtitleText(at: 2.0)
        #expect(engine.currentSubtitleText == nil && engine.currentSubtitleFormatting == nil)
        engine.updateSubtitleText(at: 1.25)
        #expect(engine.currentSubtitleText == "Cast & Crew: Hello.\nGuest: Welcome.")
        let runs = try #require(engine.currentSubtitleFormatting?.dialogue)
        #expect(runs.map(\.text) == ["Cast & Crew: ", "Hello.", "\nGuest: ", "Welcome."])
        #expect(runs.map(\.emphasis) == [[], .italic, [], .bold])
        engine.selectSubtitleTrack(-1)
        #expect(engine.currentSubtitleText == nil && engine.currentSubtitleFormatting == nil)
    }

    @Test func realSidecarHandlesWhitespaceAndNeverTurnsNotesIntoCaptions() async throws {
        let document = [
            "\u{feff}WEBVTT - Episode captions", "",
            "NOTE\tAn example for the caption editor",
            "00:01.000 --> 00:02.500",
            "Not dialogue", " \t ",
            "STYLE", "::cue { color: magenta }", "",
            "line-one", "00:01.200\t-->\t00:02.000\talign:center",
            "<b>Wait</b> &amp; <i>listen</i>.", "  ",
            "00:02.000  -->  00:02.800",
            "<u>The hallway</u> is clear."
        ].joined(separator: "\r\n")
        let url = try file(document, extension: "vtt")
        defer { try? FileManager.default.removeItem(at: url) }
        let prepared = try await ExternalSubtitleFileImportTransaction.prepareFile(url)
        #expect(prepared.timeline.cues.map(\.text) == ["Wait & listen.", "The hallway is clear."])
        let engine = VPPlayerEngine()
        engine.installPreparedExternalSubtitle(prepared)
        engine.updateSubtitleText(at: 1.1)
        #expect(engine.currentSubtitleText == nil)
        engine.updateSubtitleText(at: 1.3)
        #expect(engine.currentSubtitleText == "Wait & listen.")
        let runs = try #require(engine.currentSubtitleFormatting?.dialogue)
        #expect(runs.map(\.text) == ["Wait", " & ", "listen", "."])
        #expect(runs.map(\.emphasis) == [.bold, [], .italic, []])
        engine.updateSubtitleText(at: 2)
        #expect(engine.currentSubtitleFormatting?.dialogue.first?.emphasis == .underline)
        engine.updateSubtitleText(at: 2.8)
        #expect(engine.currentSubtitleText == nil && engine.currentSubtitleFormatting == nil)
    }

    @Test func identicalDialogueCanChangeStyleAcrossSeekTimingAndOff() async throws {
        let url = try file("""
            WEBVTT

            00:01.000 --> 00:02.000
            <b>Keep still.</b>

            00:02.000 --> 00:03.000
            <i>Keep still.</i>

            00:02.500 --> 00:03.000
            <u>Door closing</u>
            """, extension: "vtt")
        defer { try? FileManager.default.removeItem(at: url) }
        let track = try await ExternalSubtitleFileImportTransaction.prepareFile(url)
        let engine = VPPlayerEngine()
        let owner = UUID()
        engine.resetSessionState(loadedSubtitleOwner: owner)
        engine.currentTime = 1.8
        engine.installPreparedExternalSubtitle(track)
        #expect(engine.currentSubtitleFormatting?.dialogue.first?.emphasis == .bold)
        let timing = try #require(engine.externalSubtitleTimingSelection)
        #expect(engine.setExternalSubtitleTiming(200, for: timing))
        #expect(engine.currentSubtitleText == "Keep still." && engine.currentTime == 1.8)
        #expect(engine.currentSubtitleFormatting?.dialogue.first?.emphasis == .italic)
        engine.updateSubtitleText(at: 2.4)
        #expect(engine.currentSubtitleText == "Keep still.\nDoor closing")
        #expect(engine.currentSubtitleFormatting?.dialogue.map(\.emphasis) == [.italic, [], .underline])
        engine.updateSubtitleText(at: 1.2)
        #expect(engine.currentSubtitleFormatting?.dialogue.first?.emphasis == .bold)
        engine.selectSubtitleTrack(-1)
        #expect(engine.currentSubtitleText == nil && engine.currentSubtitleFormatting == nil)
        engine.selectSubtitleTrack(0)
        #expect(engine.currentSubtitleFormatting?.dialogue.first?.emphasis == .italic)
        engine.resetSessionState(loadedSubtitleOwner: owner)
        #expect(engine.currentSubtitleFormatting == nil && engine.currentSubtitleText == nil)
        engine.updateSubtitleText(at: 1.1)
        #expect(engine.currentSubtitleFormatting?.dialogue.first?.emphasis == .bold)
        engine.resetSessionState(loadedSubtitleOwner: UUID())
        engine.updateSubtitleText(at: 1.1)
        #expect(engine.currentSubtitleText == nil && engine.currentSubtitleFormatting == nil)
    }

    @Test func unfamiliarMarkupAndAnotherTrackCannotLeakPreviousFormatting() async throws {
        let vtt = try file("""
            WEBVTT

            00:01.000 --> 00:02.000
            <b>Play</b>

            00:02.000 --> 00:03.000
            <annotation><i>Resume</i></annotation>
            """, extension: "vtt")
        let srt = try file("1\n00:00:01,000 --> 00:00:02,000\nPlay\n", extension: "srt")
        defer {
            try? FileManager.default.removeItem(at: vtt)
            try? FileManager.default.removeItem(at: srt)
        }
        let formatted = try await ExternalSubtitleFileImportTransaction.prepareFile(vtt)
        let plain = try await ExternalSubtitleFileImportTransaction.prepareFile(srt)
        let engine = VPPlayerEngine()
        let styledID = try engine.addPreparedExternalSubtitle(formatted, key: nil)
        let plainID = try engine.addPreparedExternalSubtitle(plain, key: nil)
        engine.currentTime = 1.5
        engine.selectSubtitleTrack(styledID)
        #expect(engine.currentSubtitleFormatting?.dialogue.first?.emphasis == .bold)
        engine.selectSubtitleTrack(plainID)
        #expect(engine.currentSubtitleText == "Play" && engine.currentSubtitleFormatting == nil)
        engine.selectSubtitleTrack(styledID)
        engine.updateSubtitleText(at: 2.2)
        #expect(engine.currentSubtitleText == "Resume" && engine.currentSubtitleFormatting == nil)
    }

    @Test func formattingBudgetKeepsTheLateDialogueReadable() async throws {
        func timestamp(_ seconds: Int) -> String { String(format: "%02d:%02d.000", seconds / 60, seconds % 60) }
        let payload = String(repeating: "<b>Bold</b><i>Italic</i>", count: 32)
        let blocks = (0..<350).map { "\(timestamp($0)) --> \(timestamp($0 + 1))\n\(payload)" }
        let url = try file("WEBVTT\n\n" + blocks.joined(separator: "\n\n"), extension: "vtt")
        defer { try? FileManager.default.removeItem(at: url) }
        let track = try await ExternalSubtitleFileImportTransaction.prepareFile(url)
        #expect(track.timeline.cues.count == 350)
        #expect(track.timeline.frame(at: 0.5)?.formatted != nil)
        let end = try #require(track.timeline.frame(at: 349.5))
        #expect(end.formatted == nil)
        #expect(end.text == String(repeating: "BoldItalic", count: 32))
    }

    private func file(_ contents: String, extension ext: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("vpstudio-vtt-\(UUID())").appendingPathExtension(ext)
        try Data(contents.utf8).write(to: url)
        return url
    }
}
