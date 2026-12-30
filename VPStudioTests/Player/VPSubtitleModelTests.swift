import Foundation
import Testing
@testable import VPStudio

@MainActor
private final class FakeTrack: VPSubtitleTrack {
    let subtitleID: String
    let name: String
    let languageCode: String?
    let isImageSubtitle = false
    let isForced = false
    var cues: [VPSubtitlePart]
    init(_ id: String, _ cues: [(Double, Double, String)]) {
        subtitleID = id; name = id; languageCode = id
        self.cues = cues.map { VPSubtitlePart(start: $0.0, end: $0.1, text: NSAttributedString(string: $0.2)) }
    }
    func parts(at time: TimeInterval) -> [VPSubtitlePart] { cues.filter { $0.isActive(at: time) } }
}

@MainActor
@Suite("VPStudio subtitle model")
struct VPSubtitleModelTests {
    @Test func cuesFollowTheClock() {
        let model = VPSubtitleModel()
        let english = FakeTrack("en", [(1, 2, "Hello"), (3, 4, "Bye")])
        model.setTracks([english])
        model.select(english)
        #expect(!model.update(at: 0.5) && model.parts.isEmpty)
        #expect(model.update(at: 1.2) && model.parts.map(\.text?.string) == ["Hello"])
        #expect(!model.update(at: 1.5), "Same cue: nothing changed")
        #expect(model.update(at: 2.5) && model.parts.isEmpty)
        #expect(!model.update(at: .nan) && !model.update(at: -1))
    }

    @Test func aDelayShowsCuesLaterAndAppliesAtOnce() {
        let model = VPSubtitleModel()
        let track = FakeTrack("en", [(1, 2, "Hello")])
        model.setTracks([track]); model.select(track)
        model.update(at: 1.2)
        model.delay = 0.5
        #expect(model.parts.isEmpty, "1.2 − 0.5 is before the cue")
        model.update(at: 2.2)
        let part = try? #require(model.parts.first)
        #expect(part?.start == 1.5 && part?.end == 2.5)
    }

    @Test func switchingLanguagesNeverKeepsTheOldLine() {
        let model = VPSubtitleModel()
        let english = FakeTrack("en", [(1, 5, "Hello")])
        let french = FakeTrack("fr", [(3, 5, "Bonjour")])
        model.setTracks([english, french]); model.select(english)
        model.update(at: 2)
        model.select(french)
        #expect(model.parts.isEmpty, "French has no cue at 2 s; the English line must go")
        model.update(at: 3.5)
        #expect(model.parts.map(\.text?.string) == ["Bonjour"])
        model.setTracks([english])
        #expect(model.selected == nil && model.parts.isEmpty, "A track that went away is deselected")
    }

    @Test func aFloodedFrameIsBoundedWithoutSplittingALetter() {
        let emoji = String(repeating: "😀", count: VPSubtitleModel.maximumActiveCharacters)
        let many = (0..<100).map { VPSubtitlePart(start: 0, end: 1, text: NSAttributedString(string: "x\($0)")) }
        #expect(VPSubtitleModel.bounded(many).count == VPSubtitleModel.maximumActiveCues)
        let bounded = VPSubtitleModel.bounded([VPSubtitlePart(start: 0, end: 1, text: NSAttributedString(string: emoji))])
        let text = try? #require(bounded.first?.text?.string)
        #expect((text?.utf16.count ?? 0) <= VPSubtitleModel.maximumActiveCharacters)
        #expect(text?.unicodeScalars.allSatisfy { $0 == "😀" } == true, "No half emoji")
    }

    @Test func aNativeTrackFeedsTheModelFromTheEngine() async throws {
        let (pipeline, opened) = try await NativeEngineFixtures.pipeline("NativeMediaLateCaption.mkv")
        defer { pipeline.stop() }
        pipeline.start(at: 9)
        _ = await NativeEngineFixtures.wait(10) { pipeline.video.level.count > 0 }
        let track = NativeSubtitleTrack(try #require(opened.subtitles.first))
        #expect(!track.isImageSubtitle && track.languageCode != "fr")
        let model = VPSubtitleModel()
        model.setTracks([track]); model.select(track)
        #expect(model.update(at: 9))
        #expect(model.parts.first?.text?.string.contains("began before the keyframe") == true)
    }
}
