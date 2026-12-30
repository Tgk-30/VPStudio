import Foundation
import Testing
@testable import VPStudio

@Suite("Indexed external captions")
struct SubtitleCueTimelineTests {
    @Test func discontinuousSeeksMatchLinearLookupInOriginalFileOrder() throws {
        var seed: UInt64 = 336_813
        func next(_ upper: Int) -> Int {
            seed = 2_862_933_555_777_941_757 &* seed &+ 3_037_000_493
            return Int((seed >> 24) % UInt64(upper))
        }
        var cues: [SubtitleParser.SubtitleCue] = []
        for index in 0..<256 {
            let start = Double(next(4_000) - 20) / 4
            let end = start + Double(next(200)) / 4
            cues.append(.init(id: index % 11, startTime: start, endTime: end,
                              text: index % 9 == 0 ? "" : "Line \(index) 👩🏽‍🚀\n第二行"))
        }
        let timeline = SubtitleCueTimeline(cues: cues)
        var clocks = cues.flatMap { [$0.startTime, $0.endTime] }.reversed().filter { $0 >= 0 }
        clocks += (0..<400).map { _ in Double(next(4_000)) / 4 }
        for time in clocks {
            let frame = try #require(timeline.frame(at: time))
            let expected = SubtitleParser.activeText(at: time, in: cues)
            #expect(frame.interval.contains(time) && frame.text == expected, "Clock: \(time)")
            // The engine reuses this result throughout the reported window.
            let inside = frame.interval.upperBound.isFinite ? frame.interval.upperBound.nextDown : time + 1_000
            #expect(frame.interval.contains(inside))
            #expect(SubtitleParser.activeText(at: inside, in: cues) == frame.text)
        }
    }

    @Test func gapsAndSimultaneousEndsAndStartsGetExactHalfOpenWindows() throws {
        let timeline = SubtitleCueTimeline(cues: [
            .init(id: 7, startTime: 8, endTime: .infinity, text: "Open ended"),
            .init(id: 7, startTime: 2, endTime: 4, text: "First"),
            .init(id: 8, startTime: 4, endTime: 6, text: "Second"),
            .init(id: 9, startTime: -8, endTime: 1, text: "Already showing"),
            .init(id: 0, startTime: 1, endTime: 1, text: "Marker"),
            .init(id: 0, startTime: .nan, endTime: 3, text: "Bad start"),
            .init(id: 1, startTime: 1.5, endTime: .nan, text: "Bad end"),
            .init(id: 0, startTime: 6.1, endTime: 7.5, text: "")
        ])
        let expected: [(TimeInterval, Range<TimeInterval>, String?)] = [
            (0, 0..<1, "Already showing"), (1, 1..<2, nil), (2, 2..<4, "First"),
            (4, 4..<6, "Second"), (6, 6..<8, nil), (8, 8..<Double.infinity, "Open ended")
        ]
        for (time, interval, text) in expected {
            let frame = try #require(timeline.frame(at: time))
            #expect(frame.interval == interval && frame.text == text)
        }
        for invalid in [-1.0, .nan, .infinity, -.infinity] {
            #expect(timeline.frame(at: invalid) == nil)
        }
    }

    @Test func textBudgetAndTrackCapRemainTheSameAsForLinearLookup() {
        let astronaut = "👩🏽‍🚀"
        let overlapping = (0..<128).map { index in
            SubtitleParser.SubtitleCue(id: index, startTime: 0, endTime: 2,
                text: index < 3 ? String(repeating: astronaut, count: 4_010) : "Cue \(index)")
        }
        let cappedText = SubtitleCueTimeline(cues: overlapping).frame(at: 1)?.text
        #expect(cappedText == SubtitleParser.activeText(at: 1, in: overlapping))
        #expect(cappedText?.count == 8_192)

        let many = (0..<10_001).map { index in
            SubtitleParser.SubtitleCue(id: index, startTime: index == 10_000 ? 0 : 2, endTime: 4, text: "Cue \(index)")
        }
        let timeline = SubtitleCueTimeline(cues: many)
        #expect(timeline.inputCueCount == 10_001 && timeline.cues.count == 10_000)
        #expect(timeline.frame(at: 0)?.text == nil)
        #expect(timeline.frame(at: 2)?.text == SubtitleParser.activeText(at: 2, in: many))
    }

    @Test @MainActor func engineCacheDoesNotLeakAcrossSeekOffTimingOrTrackReplacement() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func file(_ label: String) throws -> Subtitle {
            let url = folder.appendingPathComponent(label + ".srt")
            let content = """
                1
                00:00:02,000 --> 00:00:06,000
                \(label) first

                2
                00:00:01,000 --> 00:00:04,000
                \(label) second
                """
            try content.write(to: url, atomically: true, encoding: .utf8)
            return Subtitle(id: label, language: "en", fileName: url.lastPathComponent, url: url.absoluteString, format: .srt)
        }
        let engine = VPPlayerEngine()
        let one = try file("Original"), two = try file("Other"), replacement = try file("Replacement")
        engine.currentTime = 3
        await engine.loadExternalSubtitlesAsync([one, two])
        #expect(engine.currentSubtitleText == "Original first\nOriginal second")
        engine.updateSubtitleText(at: 4)
        #expect(engine.currentSubtitleText == "Original first")
        engine.updateSubtitleText(at: 1.5)
        #expect(engine.currentSubtitleText == "Original second")
        engine.subtitleOffset = 3
        engine.updateSubtitleText(at: 1.5)
        #expect(engine.currentSubtitleText == "Original first")
        engine.subtitleOffset = 0

        engine.selectSubtitleTrack(1)
        #expect(engine.currentSubtitleText == "Other first\nOther second")
        engine.selectSubtitleTrack(-1)
        engine.updateSubtitleText(at: 3)
        #expect(engine.currentSubtitleText == nil)
        engine.selectSubtitleTrack(0)
        #expect(engine.currentSubtitleText == "Original first\nOriginal second")
        engine.installPreparedExternalSubtitle(try await PreparedExternalSubtitle.loadAsync(replacement))
        #expect(engine.currentSubtitleText == "Replacement first\nReplacement second")
        engine.updateSubtitleText(at: .infinity)
        #expect(engine.currentSubtitleText == nil)
        engine.updateSubtitleText(at: 3.25)
        #expect(engine.currentSubtitleText == "Replacement first\nReplacement second")

        let original = try #require(engine.subtitleTranslationSource)
        let translated = original.cues.map { cue in
            SubtitleParser.SubtitleCue(id: cue.id, startTime: cue.startTime, endTime: cue.endTime, text: "Translated \(cue.id)")
        }
        let translatedTimeline = try await SubtitleCueTimeline.prepare(translated)
        let translationTrack = try engine.installSubtitleTranslation(translatedTimeline, from: original, language: .french)
        engine.selectSubtitleTrack(translationTrack)
        #expect(engine.currentSubtitleText == "Translated 1\nTranslated 2")
        engine.updateSubtitleText(at: 4.5)
        #expect(engine.currentSubtitleText == "Translated 1")
        engine.updateSubtitleText(at: 1.5)
        #expect(engine.currentSubtitleText == "Translated 2")
        #expect(throws: SubtitleTranslationError.sourceChanged) {
            try engine.installSubtitleTranslation(translatedTimeline, from: original, language: .french)
        }

        engine.resetSessionState()
        engine.updateSubtitleText(at: 3.25)
        #expect(engine.currentSubtitleText == nil)
    }
}
