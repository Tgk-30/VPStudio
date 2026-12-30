import Foundation
import Testing
#if canImport(UIKit)
import SwiftUI
import UIKit
#endif
@testable import VPStudio

@Suite("SubRip static alignment") @MainActor
struct SubRipAlignmentImportTests {
    private let signAndDialogue = #"""
        1
        00:00:00,250 --> 00:00:01,750
        {\an8}<i>North &lt;Gate&gt; &amp; Bridge</i>

        1
        00:00:00,750 --> 00:00:02,000
        Wait for me.
        """#

    @Test func positionedSubRipSignStaysSeparateFromDialogueInWindowAndNativeHLS() throws {
        let prepared = try prepare(signAndDialogue)
        let timeline = prepared.timeline
        let both = try #require(timeline.frame(at: 1))
        #if os(visionOS)
        if let output = ProcessInfo.processInfo.environment["VPSTUDIO_SRT_ALIGNMENT_OUTPUT"] {
            let content = try #require(both.formatted ?? NativeWindowCaptionContent.plain(both.text))
            let view = ZStack {
                Color(red: 0.09, green: 0.24, blue: 0.39)
                NativeWindowCaptionLayer(content: content, fontSize: 29, appearance: .default,
                    topInset: 24, bottomInset: 46, videoAspectRatio: 16.0 / 9)
            }.frame(width: 640, height: 360)
            let image = try #require(ImageRenderer(content: view).uiImage)
            try #require(image.pngData()).write(to: URL(fileURLWithPath: output).appendingPathComponent("srt-sign-and-dialogue.png"))
        }
        #endif
        #expect(timeline.cues.map(\.id) == [1, 2])
        #expect(timeline.frame(at: 0.249)?.text == nil)
        #expect(timeline.frame(at: 0.25)?.text == "North <Gate> & Bridge")
        #expect(both.text == "North <Gate> & Bridge\nWait for me.")
        #expect(both.formatted?.dialogue == [.init(text: "Wait for me.")])
        let sign = both.formatted?.positioned.first
        #expect(sign?.runs == [.init(text: "North <Gate> & Bridge", emphasis: .italic)])
        let top = "line:5.00000%,start position:50.00000%,center align:center"
        #expect(sign?.placement.webVTTSettings == top)
        #expect(timeline.frame(at: 1.75)?.text == "Wait for me.")
        #expect(timeline.frame(at: 2)?.text == nil)

        let schedule = try NativeLoadedTextTrack(cues: timeline.cues, duration: 2, offset: 0.125, styles: timeline.styles)
        let overlap = schedule.samples.first { $0.start == 37_500 }
        #expect(overlap?.end == 97_500 && overlap?.dialogue == both.formatted?.dialogue)
        #expect(overlap?.positioned.first?.placement.webVTTSettings == top)
        let source = NativeLoadedSubtitleHLS.Source(id: 5, name: "Signs", language: "en", offset: 0.125,
                                                    cues: timeline.cues, styles: timeline.styles)
        let rendition = try NativeLoadedSubtitleHLS(plan: Self.videoOnlyPlan(), sources: [source], requiredID: 5, sourceTime: 0)
        let track = try #require(rendition.choices.first?.track)
        let response = try rendition.response(.subtitle(track: track, sequence: 0))
        let bytes = try #require(response)
        let vtt = String(decoding: bytes, as: UTF8.self)
        #expect(vtt.contains("00:00:00.125 --> 00:00:00.625 \(top)\n<i>North &lt;Gate&gt; &amp; Bridge</i>"))
        #expect(vtt.contains("00:00:00.625 -->") && vtt.contains("\nWait for me."))
        #expect(!vtt.contains(#"{\an8}"#))
    }

    @Test(arguments: Array(1...9))
    func onlyTheStaticKeypadPlacementChangesTheCaptionBox(anchor: Int) throws {
        let cue = "00:00:00,000 --> 00:00:01,000\n" + #"{\an\#(anchor)}"# + "Sign"
        let prepared = try prepare(cue)
        let visible = prepared.timeline.frame(at: 0)
        #expect(visible?.text == "Sign")
        let placement = visible?.formatted?.positioned.first?.placement
        if anchor == 2 {
            #expect(placement == nil)
        } else {
            #expect(placement?.x == [0.05, 0.5, 0.95][(anchor - 1) % 3])
            #expect(placement?.y == [0.95, 0.5, 0.05][(anchor - 1) / 3])
        }
    }

    @Test(arguments: [#"Literal {\an8}"#, #"{\an0}Out of range"#, #"{\an10}Not a keypad value"#,
                      #"{\an8\pos(500,700)}Compound"#, #"{\an8}{\an1}Conflicting"#, #"&lt;i&gt;{\an8}Example"#])
    func unsupportedOrNonLeadingMarkupDoesNotBecomePositioning(payload: String) throws {
        let prepared = try prepare("1\n00:00:00,000 --> 00:00:01,000\n" + payload)
        #expect(prepared.timeline.frame(at: 0)?.formatted?.positioned.isEmpty ?? true)
        #expect(prepared.timeline.frame(at: 0)?.text == SubtitleParser.decodeVTTEntities(payload))
    }

    private func prepare(_ text: String) throws -> PreparedExternalSubtitle {
        try PreparedExternalSubtitle.parseBody(Data(text.utf8),
            source: Subtitle(id: "srt-alignment", language: "en", fileName: "signs.en.srt", url: "", format: .srt))
    }

    static func videoOnlyPlan() throws -> NativeMediaVODPlan {
        // A synthetic description only: no media file, engine or server.
        let configuration = Data([1, 100, 0, 10, 255, 225, 0])
        let catalog = NativeMatroskaCueCatalog(sourceLength: 128, timestampScaleNanoseconds: 1_000_000, durationTicks: 2_000,
            tracks: [.init(number: 1, type: 1, codecID: "V_MPEG4/ISO/AVC", codecPrivate: configuration)],
            cues: [.init(trackNumber: 1, start: 0, duration: nil, clusterOffset: 64, relativeOffset: nil)])
        let track = NativeMediaRemuxProducer.Track(index: 0, codec: .h264, timeBase: .init(numerator: 1, denominator: 1_000),
            language: nil, title: nil, isDefault: true, isForced: false)
        let manifest = NativeMediaRemuxProducer.Manifest(sessionID: UUID(), tracks: [track], sourceDuration: 2,
            requestedSourceTime: 0, decodeAnchorSourceTime: 0, timestampShiftMicroseconds: 0, trackOffsets: [0: 0], trackDecodeStarts: [0: 0])
        func box(_ type: String, _ payload: Data) -> Data {
            let size = UInt32(payload.count + 8)
            return Data((0..<4).map { UInt8((size >> ((3 - $0) * 8)) & 255) }) + Data(type.utf8) + payload
        }
        var visual = Data(repeating: 0, count: 78)
        visual[24] = 5; visual[26] = 2; visual[27] = 208
        let entry = box("avc1", visual + box("avcC", configuration))
        var description = box("stsd", Data([0, 0, 0, 0, 0, 0, 0, 1]) + entry)
        for type in ["stbl", "minf", "mdia", "trak", "moov"] { description = box(type, description) }
        let initialization = box("ftyp", Data("isom".utf8)) + description
        return try NativeMediaVODPlan(catalog: catalog, manifest: manifest, initializations: [0: initialization], frameDuration: 1 / 24.0)
    }
}
