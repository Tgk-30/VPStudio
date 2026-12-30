import Foundation
import SwiftUI
import Testing
#if canImport(UIKit)
import UIKit
#endif
@testable import VPStudio

@MainActor
@Suite("WebVTT with incorrect source metadata")
struct MislabeledSubtitleFormatTests {
    private let webVTT = """
        WEBVTT - Fixture sidecar

        signal
        00:01.200 --> 00:03.500 line:12%,start position:20%,line-left align:left
        <i>North Gate</i>

        00:01.300 --> 00:03.500 align:center
        <b>Follow the light.</b>

        00:04.000 --> 00:05.000 align:center
        Back at the station.
        """

    @Test func downloadsUseTheHeaderWhenAnSRTLabelWouldDropPositionedCues() throws {
        let source = Subtitle(id: "track", language: "en", fileName: "Episode.en.srt", url: "", format: .srt)
        let file = try PlayerExternalSubtitleWriter.write(content: webVTT, source: source)
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(file.pathExtension == "vtt")
        var pending = source
        pending.url = file.absoluteString
        let prepared = try PreparedExternalSubtitle.load(pending)
        #expect(prepared.subtitle.format == .vtt && prepared.subtitle.fileName == source.fileName)
        let engine = VPPlayerEngine()
        engine.installPreparedExternalSubtitle(prepared)
        engine.updateSubtitleText(at: 2.25)
        #expect(engine.currentSubtitleText == "North Gate\nFollow the light.")
        let content = try #require(engine.currentSubtitleFormatting)
        #expect(content.positioned.flatMap(\.runs).map(\.text) == ["North Gate"])
        #expect(content.dialogue.map(\.text) == ["Follow the light."])
        try capture(content, file: "webvtt-recovered-active")
        engine.updateSubtitleText(at: 3.5)
        #expect(engine.currentSubtitleText == nil && engine.currentSubtitleFormatting == nil)
        engine.updateSubtitleText(at: 4.25)
        #expect(engine.currentSubtitleText == "Back at the station.")
        engine.updateSubtitleText(at: 1.25)
        #expect(engine.currentSubtitleText == "North Gate")
        engine.selectSubtitleTrack(-1)
        #expect(engine.currentSubtitleText == nil && engine.currentSubtitleFormatting == nil)
    }

    @Test(arguments: [String.Encoding.utf8, .utf16LittleEndian])
    func localImportKeepsDetectedFormatButDoesNotTakeOwnership(encoding: String.Encoding) throws {
        let source = "\u{FEFF}" + webVTT.replacingOccurrences(of: "\n", with: "\r\n")
        let data = try #require(source.data(using: encoding))
        let file = try fixture(data, fileExtension: "srt")
        defer { try? FileManager.default.removeItem(at: file) }
        let prepared = try PreparedExternalSubtitle.loadLocalFile(file)
        #expect(prepared.subtitle.format == .vtt && prepared.subtitle.url.isEmpty)
        #expect(prepared.timeline.frame(at: 2)?.text == "North Gate\nFollow the light.")
        #expect(try Data(contentsOf: file) == data)
    }

    @Test func signaturesDoNotMakeUnsupportedOrEmptyFilesAdmissible() throws {
        let unsupported = try fixture(Data(webVTT.utf8), fileExtension: "txt")
        defer { try? FileManager.default.removeItem(at: unsupported) }
        #expect(throws: ExternalSubtitlePreparationError.unsupportedFormat) {
            try PreparedExternalSubtitle.loadLocalFile(unsupported)
        }
        let noCues = try fixture(Data("WEBVTT\n\nNOTE This is not a cue.\n".utf8), fileExtension: "srt")
        defer { try? FileManager.default.removeItem(at: noCues) }
        #expect(throws: ExternalSubtitlePreparationError.noVisibleCues) {
            try PreparedExternalSubtitle.loadLocalFile(noCues)
        }
        for word in ["WEBVTTish", "<WEBVTT", " WEBVTT", "webvtt"] {
            let ordinary = "\(word)\n\n1\n00:00:01,200 --> 00:00:02,400\nWEBVTT in dialogue\n"
            let file = try fixture(Data(ordinary.utf8), fileExtension: "srt")
            defer { try? FileManager.default.removeItem(at: file) }
            let track = try PreparedExternalSubtitle.loadLocalFile(file)
            #expect(track.subtitle.format == .srt)
            #expect(track.timeline.frame(at: 2)?.text == "WEBVTT in dialogue")
        }
    }

    private func fixture(_ data: Data, fileExtension: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension(fileExtension)
        try data.write(to: url)
        return url
    }

    private func capture(_ content: NativeWindowCaptionContent, file: String) throws {
        #if canImport(UIKit)
        guard let root = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_MISLABELED_CAPTION_OUTPUT"] else { return }
        let folder = URL(fileURLWithPath: root, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let view = ZStack {
            Color(red: 0.09, green: 0.18, blue: 0.27)
            NativeWindowCaptionLayer(content: content, fontSize: 24, appearance: .default,
                topInset: 28, bottomInset: 72, videoAspectRatio: 16.0 / 9)
        }.frame(width: 720, height: 405)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let data = try #require(renderer.uiImage?.pngData())
        try data.write(to: folder.appending(path: file + ".png"))
        #endif
    }
}
