import Foundation
import Testing
@testable import VPStudio

@Suite("Independent loaded subtitle timing")
@MainActor
struct ExternalSubtitleTimingTests {
    @Test func switchingLanguagesRestoresEachCorrectionWithoutMovingTheClock() throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let en = try subtitle(dir, language: "en", times: "00:00:08,500 --> 00:00:09,500", text: "English")
        let fr = try subtitle(dir, language: "fr", times: "00:00:07,000 --> 00:00:07,900", text: "Français")
        let engine = VPPlayerEngine()
        engine.currentTime = 8
        engine.subtitleOffset = 0.2
        engine.loadExternalSubtitles([en, fr])

        let first = try #require(engine.externalSubtitleTimingSelection)
        #expect(engine.currentSubtitleText == nil)
        #expect(engine.setExternalSubtitleTiming(1_000, for: first))
        #expect(engine.currentSubtitleText == "English")

        engine.selectSubtitleTrack(1)
        let second = try #require(engine.externalSubtitleTimingSelection)
        #expect(engine.externalSubtitleTiming(for: second)?.milliseconds == 200)
        #expect(engine.externalSubtitleTiming(for: second)?.usesTitleDefault == true)
        #expect(engine.currentSubtitleText == nil)
        #expect(!engine.setExternalSubtitleTiming(6_000, for: first))
        #expect(engine.setExternalSubtitleTiming(-700, for: second))
        #expect(engine.currentSubtitleText == "Français")

        engine.selectSubtitleTrack(0)
        let current = try #require(engine.externalSubtitleTimingSelection)
        #expect(engine.externalSubtitleTiming(for: current)?.milliseconds == 1_000)
        #expect(engine.currentSubtitleText == "English")
        engine.updateSubtitleText(at: 8.5)
        #expect(engine.currentSubtitleText == nil)
        engine.updateSubtitleText(at: 7.5)
        #expect(engine.currentSubtitleText == "English")
        #expect(!engine.setExternalSubtitleTiming(0, for: first))
        #expect(engine.currentTime == 8 && !engine.isPlaybackRequested && !engine.isPlaying)
        #expect(engine.subtitleOffset == 0.2)
    }

    @Test func explicitZeroIsDistinctFromReturningToTheTitleDefault() throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let track = try subtitle(dir, language: "en", times: "00:00:08,500 --> 00:00:09,500", text: "First")
        let engine = VPPlayerEngine()
        engine.currentTime = 8
        engine.subtitleOffset = 1
        engine.loadExternalSubtitles([track])
        let selection = try #require(engine.externalSubtitleTimingSelection)
        #expect(engine.currentSubtitleText == "First")

        #expect(engine.setExternalSubtitleTiming(0, for: selection))
        #expect(engine.externalSubtitleTiming(for: selection)?.milliseconds == 0)
        #expect(engine.externalSubtitleTiming(for: selection)?.usesTitleDefault == false)
        #expect(engine.currentSubtitleText == nil)
        // An explicit change to the title default doesn't erase the per-track reset.
        engine.subtitleOffset = 0.9
        engine.updateSubtitleText(at: 8)
        #expect(engine.currentSubtitleText == nil)
        #expect(engine.setExternalSubtitleTiming(nil, for: selection))
        #expect(engine.externalSubtitleTiming(for: selection)?.usesTitleDefault == true)
        #expect(engine.currentSubtitleText == "First")
    }

    @Test func translationInheritsTheInitialCorrectionButCanBeAdjustedIndependently() throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let track = try subtitle(dir, language: "en", times: "00:00:08,500 --> 00:00:09,500", text: "First")
        let engine = VPPlayerEngine()
        engine.currentTime = 8
        engine.loadExternalSubtitles([track])
        let original = try #require(engine.externalSubtitleTimingSelection)
        #expect(engine.setExternalSubtitleTiming(750, for: original))
        let source = try #require(engine.subtitleTranslationSource)
        let translation = try engine.installSubtitleTranslation(
            [.init(id: 1, startTime: 8.5, endTime: 9.5, text: "Première ligne")], from: source, language: .french)
        engine.selectSubtitleTrack(translation)
        let translated = try #require(engine.externalSubtitleTimingSelection)
        #expect(engine.externalSubtitleTiming(for: translated)?.milliseconds == 750)
        #expect(engine.currentSubtitleText == "Première ligne")
        #expect(engine.setExternalSubtitleTiming(-40_000, for: translated))
        #expect(engine.externalSubtitleTiming(for: translated)?.milliseconds == -10_000)
        #expect(engine.currentSubtitleText == nil)
        engine.selectSubtitleTrack(0)
        #expect(engine.currentSubtitleText == "First")
    }

    @Test func staleTimingControlCannotTargetAnIdenticalNumericIDAfterReplacement() throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let track = try subtitle(dir, language: "en", times: "00:00:08,500 --> 00:00:09,500", text: "First")
        let engine = VPPlayerEngine()
        engine.currentTime = 8
        engine.loadExternalSubtitles([track])
        let old = try #require(engine.externalSubtitleTimingSelection)
        #expect(engine.setExternalSubtitleTiming(750, for: old))
        engine.selectSubtitleTrack(-1)
        #expect(!engine.setExternalSubtitleTiming(-750, for: old))
        engine.resetSessionState()
        engine.currentTime = 8
        engine.loadExternalSubtitles([track])
        let replacement = try #require(engine.externalSubtitleTimingSelection)
        #expect(replacement.trackID == old.trackID)
        #expect(engine.externalSubtitleTiming(for: replacement)?.usesTitleDefault == true)
        #expect(!engine.setExternalSubtitleTiming(1_000, for: old))
        #expect(engine.currentSubtitleText == nil)
    }

    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("CaptionTiming-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func subtitle(_ directory: URL, language: String, times: String, text: String) throws -> Subtitle {
        let url = directory.appendingPathComponent("\(language).srt")
        try "1\n\(times)\n\(text)".write(to: url, atomically: true, encoding: .utf8)
        return .init(id: language, language: language, fileName: url.lastPathComponent, url: url.absoluteString, format: .srt)
    }
}
