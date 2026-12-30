import Foundation
import Testing
import UIKit
@testable import VPStudio

@Suite("Native engine embedded subtitle session", .serialized)
@MainActor
struct NativeEngineSubtitleSessionTests {
    @Test(arguments: ["hdmv_pgs_subtitle", "dvd_subtitle"])
    func bitmapTimingFollowsTheSelectedTrackAndClearsAtTheShiftedEnd(codec: String) throws {
        let source = NativeEngineSubtitleTrack(index: 1, codec: codec, language: "en", title: nil,
            isBitmap: true, isDefault: true, isForced: false)
        let image = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 4)).image { context in
            UIColor.green.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 4))
        }
        let frame = CGRect(x: 40, y: 24, width: 8, height: 4)
        source.add(.init(start: 2, end: codec == "dvd_subtitle" ? 4 : .infinity, text: nil,
            image: image.cgImage, frame: frame, canvas: CGSize(width: 720, height: 480)))
        source.clear(at: 4)
        let track = NativeSubtitleTrack(source)
        let model = VPSubtitleModel()
        let room = ImmersiveEmbeddedCaptions(model: model)
        model.setTracks([track])
        model.select(track)
        model.update(at: 2)
        #expect(room.regions.count == 1)
        model.delay = PlayerSubtitleSyncPolicy.embeddedDelay(offsetSeconds: -0.5, track: model.selected)
        #expect(model.parts.isEmpty && room.regions.isEmpty)
        model.update(at: 4)
        #expect(model.parts.first?.end == 4.5)
        #expect(room.regions.first?.origin == frame.origin)
        model.update(at: 4.5)
        #expect(room.regions.isEmpty)
        model.update(at: 1.5)
        model.delay = PlayerSubtitleSyncPolicy.embeddedDelay(offsetSeconds: 0.5, track: model.selected)
        #expect(model.parts.first?.start == 1.5)
        #expect(room.regions.count == 1)
        model.select(nil)
        #expect(model.parts.isEmpty && room.regions.isEmpty)
        #expect(PlayerSubtitleSyncPolicy.embeddedDelay(offsetSeconds: 0.5, track: model.selected) == 0)
    }

    private func store(_ codec: String, bitmap: Bool) -> NativeEngineSubtitleTrack {
        NativeEngineSubtitleTrack(index: 1, codec: codec, language: nil, title: nil,
            isBitmap: bitmap, isDefault: false, isForced: false)
    }

    private func line(_ start: Double, _ end: Double, _ text: String) -> NativeEngineCue {
        NativeEngineCue(start: start, end: end, text: text, image: nil, frame: nil, canvas: nil)
    }

    private func picture(_ start: Double, _ end: Double = .infinity, x: Double = 0) -> NativeEngineCue {
        NativeEngineCue(start: start, end: end, text: nil, image: nil,
            frame: CGRect(x: x, y: 0, width: 8, height: 4), canvas: nil)
    }

    @Test func linesReadAgainAfterSeekingBackAreNotStoredTwice() {
        let track = store("ass", bitmap: false)
        for index in 0..<200 { track.add(line(Double(index / 2), Double(index / 2) + 3, "Line \(index)")) }
        for index in 60..<200 { track.add(line(Double(index / 2), Double(index / 2) + 4, "Line \(index)")) }
        #expect(track.count == 200)
        // The longer reading of a line wins.
        #expect(track.cues(at: 53.5).compactMap(\.text)
            == ["Line 100", "Line 101", "Line 102", "Line 103", "Line 104", "Line 105", "Line 106", "Line 107"])
    }

    @Test func linesArrivingOutOfOrderShowInTimeOrderAndTiesInArrivalOrder() {
        let track = store("subrip", bitmap: false)
        track.add(line(30, 90, "late"))
        track.add(line(10, 90, "first of two"))
        track.add(line(20, 90, "middle"))
        track.add(line(10, 90, "second of two"))
        track.add(line(5, 90, "early"))
        #expect(track.cues(at: 40).compactMap(\.text) == ["early", "first of two", "second of two", "middle", "late"])
    }

    @Test func anUnendedLineStopsAtTheNextOne() {
        let track = store("subrip", bitmap: false)
        track.add(line(1, .infinity, "open"))
        track.add(line(4, 6, "next"))
        #expect(track.cues(at: 3.9).compactMap(\.text) == ["open"])
        #expect(track.cues(at: 4).compactMap(\.text) == ["next"])
    }

    @Test(arguments: ["hdmv_pgs_subtitle", "dvb_subtitle"])
    func aPictureSetEndsAtTheNextSetWhicheverIsReadFirst(codec: String) {
        let track = store(codec, bitmap: true)
        let end = codec == "dvb_subtitle" ? 60 : Double.infinity
        // Two rectangles make one set; the set at 10 is read last, after a seek back.
        for start in [20.0, 30, 10] {
            track.add(picture(start, end, x: 0))
            track.add(picture(start, end, x: 100))
        }
        track.clear(at: 35)
        for time in [10.0, 19.9, 20, 29.9, 30, 34.9] { #expect(track.cues(at: time).count == 2, "at \(time)") }
        #expect(track.cues(at: 35).isEmpty)
        // Reading a set again must not undo its end.
        track.add(picture(30, end, x: 0))
        #expect(track.count == 6 && track.cues(at: 35).isEmpty)
    }

    // Two minutes of synthetic H.264 with no audio. Five ASS events at 1…118 s:
    // dialogue, a style, a PlayRes-relative position, legacy and modern alignment.
    private let signs = "NativeMediaLongSigns.mkv"

    @Test func authoredSignsReachDistinctAnchorsWithoutDuplicatingTheRibbon() async throws {
        let (pipeline, opened) = try await NativeEngineFixtures.pipeline(signs)
        defer { pipeline.stop() }
        let source = try #require(opened.subtitles.first)
        pipeline.start(at: 0)
        let decoded = await NativeEngineFixtures.wait(5) { source.count >= 5 }
        try #require(decoded)
        let model = VPSubtitleModel()
        model.select(NativeSubtitleTrack(source))
        model.update(at: 3)
        let groups = KSEmbeddedCaptionPolicy.groupedText(model.parts)
        #expect(groups.count == 5)
        func anchor(_ text: String, _ horizontal: VPTextPosition.Horizontal, _ vertical: VPTextPosition.Vertical) -> Bool {
            let position = groups.first { $0.text.string == text }?.position
            return position?.horizontal == horizontal && position?.vertical == vertical
        }
        #expect(anchor("NORTH", .leading, .top))
        #expect(anchor("EXIT", .trailing, .top))
        #expect(anchor("WEST", .leading, .center))
        #expect(anchor("EAST", .trailing, .center))
        #expect(anchor("This way to the station.", .center, .bottom))
        let room = ImmersiveEmbeddedCaptions(model: model)
        #expect(room.content == .plain("This way to the station."))
    }

    @Test func assAndLegacyAlignmentsUseTheSameNineAnchors() {
        let style = NativeASSPlacement(header: """
            [Script Info]
            PlayResX: 1200
            PlayResY: 600
            [V4 Styles]
            Format: Alignment, Name
            Style: 7, Sign
            """)
        let legacy = [1, 2, 3, 9, 10, 11, 5, 6, 7]
        let columns: [VPTextPosition.Horizontal] = [.leading, .center, .trailing]
        let rows: [VPTextPosition.Vertical] = [.bottom, .center, .top]
        for index in 0..<9 {
            let expected = VPTextPosition(horizontal: columns[index % 3], vertical: rows[index / 3])
            #expect(style.position(for: "{\\an\(index + 1)}A") == expected)
            #expect(style.position(for: "{\\a\(legacy[index])}B") == expected)
        }
        let topRight = VPTextPosition(horizontal: .trailing, vertical: .top)
        #expect(style.position(for: "0,0,Sign,,0,0,0,,{\\unknown}Sign") == topRight)
        #expect(style.position(for: "{\\an9\\pos(600, 300)}Centre") == VPTextPosition(vertical: .center))
        #expect(style.position(for: "{\\an0\\pos(nan,2)\\alpha&HFF&}Plain") == nil)
    }

    @Test func coldResumeFindsAnIndexedLineBeyondPreroll() async throws {
        let (pipeline, opened) = try await NativeEngineFixtures.pipeline(signs)
        defer { pipeline.stop() }
        let track = try #require(opened.subtitles.first)
        pipeline.start(at: 94)
        let ready = await NativeEngineFixtures.wait(5) { pipeline.video.level.count > 0 }
        try #require(ready)
        #expect(NativeEnginePipeline.subtitlePreroll == 10)
        #expect(pipeline.prerollCount == 1)
        #expect(track.cues(at: 94).count == 5)
        #expect(track.cues(at: 118).isEmpty)
    }
}
