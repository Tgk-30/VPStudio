import Foundation
import Testing
@testable import VPStudio

fileprivate func writeTempSubtitle(
    content: String,
    fileExtension: String = "srt",
    encoding: String.Encoding = .utf8,
    prependBOM: Bool = false
) throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString)
        .appendingPathExtension(fileExtension)

    guard let encodedContent = content.data(using: encoding) else {
        throw NSError(
            domain: "VPPlayerEngineSubtitleTests",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: "Failed to encode test subtitle using \(encoding)"]
        )
    }

    var data = Data()
    if prependBOM {
        switch encoding {
        case .utf8:
            data.append(contentsOf: [0xEF, 0xBB, 0xBF])
        case .utf16BigEndian:
            data.append(contentsOf: [0xFE, 0xFF])
        case .utf16, .utf16LittleEndian:
            data.append(contentsOf: [0xFF, 0xFE])
        default:
            break
        }
    }
    data.append(encodedContent)

    try data.write(to: url, options: .atomic)
    return url
}

@Suite("External Caption Clock")
@MainActor
struct ExternalCaptionClockTests {
    private func fixture(format: SubtitleFormat) -> String {
        switch format {
        case .srt, .unknown:
            return """
            1
            00:00:00,000 --> 00:00:01,000
            First

            2
            00:00:01,000 --> 00:00:02,000
            Next

            3
            00:00:02,000 --> 00:00:02,000
            Marker

            4
            00:00:03,000 --> 00:00:06,000
            Alice

            5
            00:00:04,000 --> 00:00:05,000
            Bob
            """
        case .vtt:
            return "WEBVTT\n\n" + fixture(format: .srt)
                .replacingOccurrences(of: ",", with: ".")
        case .timedSidecar:
            return """
            [0][10]First
            [10][20]Next
            [20][20]Marker
            [30][60]Alice
            [40][50]Bob
            """
        case .bitmapSidecar:
            Issue.record("A bitmap track needs a binary fixture, not a text file.")
            return ""
        case .ttml:
            return """
            <tt xmlns="http://www.w3.org/ns/ttml"><body><div>
              <p begin="0s" end="1s">First</p>
              <p begin="1s" end="2s">Next</p>
              <p begin="2s" end="2s">Marker</p>
              <p begin="3s" end="6s">Alice</p>
              <p begin="4s" end="5s">Bob</p>
            </div></body></tt>
            """
        case .ass, .ssa:
            return """
            [Events]
            Dialogue: 0,0:00:00.00,0:00:01.00,Default,,0,0,0,,First
            Dialogue: 0,0:00:01.00,0:00:02.00,Default,,0,0,0,,Next
            Dialogue: 0,0:00:02.00,0:00:02.00,Default,,0,0,0,,Marker
            Dialogue: 0,0:00:03.00,0:00:06.00,Default,,0,0,0,,Alice
            Dialogue: 0,0:00:04.00,0:00:05.00,Default,,0,0,0,,Bob
            """
        }
    }

    @Test(arguments: [SubtitleFormat.srt, .vtt, .ass, .ssa, .ttml, .timedSidecar])
    func fileCaptionsUseHalfOpenIntervalsAndPreserveOverlaps(format: SubtitleFormat) throws {
        let url = try writeTempSubtitle(content: fixture(format: format), fileExtension: format.rawValue)
        defer { try? FileManager.default.removeItem(at: url) }
        let engine = VPPlayerEngine()
        engine.loadExternalSubtitles([
            Subtitle(id: "clock", language: "en", fileName: url.lastPathComponent,
                     url: url.absoluteString, format: format)
        ])
        engine.selectSubtitleTrack(0)

        for (time, text) in [(0.0, "First"), (1, "Next"), (4, "Alice\nBob"), (5, "Alice")] {
            engine.updateSubtitleText(at: time)
            #expect(engine.currentSubtitleText == text)
        }
        for time in [2.0, 2.5, 6] {
            engine.updateSubtitleText(at: time)
            #expect(engine.currentSubtitleText == nil)
        }
    }

    @Test func delayedZeroStartCueDoesNotAppearBeforeItsAdjustedStart() throws {
        let url = try writeTempSubtitle(content: fixture(format: .srt))
        defer { try? FileManager.default.removeItem(at: url) }
        let engine = VPPlayerEngine()
        engine.loadExternalSubtitles([
            Subtitle(id: "delay", language: "en", fileName: url.lastPathComponent,
                     url: url.absoluteString, format: .srt)
        ])
        engine.subtitleOffset = -2
        for time in [0.0, 1, 1.999] {
            engine.updateSubtitleText(at: time)
            #expect(engine.currentSubtitleText == nil)
        }
        engine.updateSubtitleText(at: 2)
        #expect(engine.currentSubtitleText == "First")
        engine.updateSubtitleText(at: 3)
        #expect(engine.currentSubtitleText == "Next")
        engine.updateSubtitleText(at: 4)
        #expect(engine.currentSubtitleText == nil)
    }

    @Test func asyncLoadAndRepeatedSeeksDoNotChangeTransportOrRestoreOff() async throws {
        let url = try writeTempSubtitle(content: fixture(format: .vtt), fileExtension: "vtt")
        defer { try? FileManager.default.removeItem(at: url) }
        let engine = VPPlayerEngine()
        await engine.loadExternalSubtitlesAsync([
            Subtitle(id: "async-clock", language: "en", fileName: url.lastPathComponent,
                     url: url.absoluteString, format: .vtt)
        ])
        engine.selectSubtitleTrack(0)
        engine.currentTime = 42
        engine.isPlaying = false
        engine.isPlaybackRequested = false
        for time in [4.0, 0, 4, 1] {
            engine.updateSubtitleText(at: time)
            #expect(engine.currentSubtitleText == (time == 4 ? "Alice\nBob" : time == 0 ? "First" : "Next"))
            #expect(engine.currentTime == 42)
            #expect(!engine.isPlaying)
            #expect(!engine.isPlaybackRequested)
        }
        engine.selectSubtitleTrack(-1)
        engine.updateSubtitleText(at: 4)
        #expect(engine.currentSubtitleText == nil)
        #expect(engine.selectedSubtitleTrack == -1)
    }

    @Test func invalidPlaybackOrOffsetClocksClearThePreviousCaption() throws {
        let url = try writeTempSubtitle(content: fixture(format: .srt))
        defer { try? FileManager.default.removeItem(at: url) }
        let engine = VPPlayerEngine()
        engine.loadExternalSubtitles([
            Subtitle(id: "finite-clock", language: "en", fileName: url.lastPathComponent,
                     url: url.absoluteString, format: .srt)
        ])
        for time in [Double.nan, .infinity, -.infinity, -1] {
            engine.updateSubtitleText(at: 0)
            #expect(engine.currentSubtitleText == "First")
            engine.updateSubtitleText(at: time)
            #expect(engine.currentSubtitleText == nil)
        }
        for offset in [Double.nan, .infinity, -.infinity] {
            engine.subtitleOffset = 0
            engine.updateSubtitleText(at: 0)
            #expect(engine.currentSubtitleText == "First")
            engine.subtitleOffset = offset
            engine.updateSubtitleText(at: 0)
            #expect(engine.currentSubtitleText == nil)
        }
    }
}

// MARK: - Subtitle Loading Tests

@Suite("VPPlayerEngine - Subtitle Loading")
struct VPPlayerEngineSubtitleLoadingTests {

    /// Creates a temporary SRT file and returns its file URL.
    private func writeTempSRT(content: String) throws -> URL {
        try writeTempSubtitle(content: content)
    }

    private let sampleSRT = """
    1
    00:00:01,000 --> 00:00:04,000
    Hello, world!

    2
    00:00:05,000 --> 00:00:08,000
    Second subtitle line.

    3
    00:00:10,500 --> 00:00:13,200
    Third cue with <b>HTML</b> tags.
    """

    private let latin1SRT = """
    1
    00:00:01,000 --> 00:00:04,000
    Café au lait
    """

    @Test @MainActor func loadExternalSubtitlesPopulatesTracks() throws {
        let engine = VPPlayerEngine()
        let url = try writeTempSRT(content: sampleSRT)
        defer { try? FileManager.default.removeItem(at: url) }

        let subtitle = Subtitle(
            id: "test-sub-1",
            language: "en",
            fileName: "movie.srt",
            url: url.absoluteString,
            format: .srt
        )

        engine.loadExternalSubtitles([subtitle])

        #expect(engine.subtitleTracks.count == 1)
        #expect(engine.subtitleTracks[0].name == "movie.srt")
        #expect(engine.subtitleTracks[0].language == "en")
        #expect(engine.subtitleTracks[0].codec == "srt")
        #expect(engine.subtitlesEnabled)
    }

    @Test @MainActor func asyncSubtitleLoadParsesAndPublishesTracks() async throws {
        let engine = VPPlayerEngine()
        let url = try writeTempSRT(content: sampleSRT)
        defer { try? FileManager.default.removeItem(at: url) }
        let subtitle = Subtitle(
            id: "async-subtitle",
            language: "en",
            fileName: "async.srt",
            url: url.absoluteString,
            format: .srt
        )

        await engine.loadExternalSubtitlesAsync([subtitle])
        engine.updateSubtitleText(at: 2)

        #expect(engine.subtitleTracks.map(\.name) == ["async.srt"])
        #expect(engine.currentSubtitleText == "Hello, world!")
    }

    @Test @MainActor func loadExternalSubtitlesDecodesUTF16SubtitleFiles() throws {
        let engine = VPPlayerEngine()
        let url = try writeTempSubtitle(
            content: sampleSRT,
            encoding: .utf16LittleEndian,
            prependBOM: true
        )
        defer { try? FileManager.default.removeItem(at: url) }

        let subtitle = Subtitle(
            id: "test-sub-utf16",
            language: "en",
            fileName: "movie.srt",
            url: url.absoluteString,
            format: .srt
        )

        engine.loadExternalSubtitles([subtitle])
        engine.updateSubtitleText(at: 2.0)

        #expect(engine.subtitleTracks.count == 1)
        #expect(engine.selectedSubtitleTrack == 0)
        #expect(engine.currentSubtitleText == "Hello, world!")
    }

    @Test @MainActor func loadExternalSubtitlesDecodesLatin1SubtitleFiles() throws {
        let engine = VPPlayerEngine()
        let url = try writeTempSubtitle(content: latin1SRT, encoding: .isoLatin1)
        defer { try? FileManager.default.removeItem(at: url) }

        let subtitle = Subtitle(
            id: "test-sub-latin1",
            language: "fr",
            fileName: "movie.srt",
            url: url.absoluteString,
            format: .srt
        )

        engine.loadExternalSubtitles([subtitle])
        engine.updateSubtitleText(at: 2.0)

        #expect(engine.subtitleTracks.count == 1)
        #expect(engine.selectedSubtitleTrack == 0)
        #expect(engine.currentSubtitleText == "Café au lait")
    }

    @Test @MainActor func loadExternalSubtitlesAutoSelectsFirstTrack() throws {
        let engine = VPPlayerEngine()
        let url = try writeTempSRT(content: sampleSRT)
        defer { try? FileManager.default.removeItem(at: url) }

        let subtitle = Subtitle(
            id: "test-sub-1",
            language: "en",
            fileName: "movie.srt",
            url: url.absoluteString,
            format: .srt
        )

        engine.loadExternalSubtitles([subtitle])
        #expect(engine.selectedSubtitleTrack == 0)
        #expect(engine.subtitlesEnabled)
    }

    @Test @MainActor func loadExternalSubtitlesWithEmptyArrayClearsState() {
        let engine = VPPlayerEngine()
        engine.currentSubtitleText = "Old text"

        engine.loadExternalSubtitles([])

        #expect(engine.subtitleTracks.isEmpty)
        #expect(engine.selectedSubtitleTrack == -1)
        #expect(engine.currentSubtitleText == nil)
        #expect(engine.subtitlesEnabled == false)
    }

    @Test @MainActor func loadMultipleExternalSubtitles() throws {
        let engine = VPPlayerEngine()
        let url1 = try writeTempSRT(content: sampleSRT)
        let url2 = try writeTempSRT(content: sampleSRT)
        defer {
            try? FileManager.default.removeItem(at: url1)
            try? FileManager.default.removeItem(at: url2)
        }

        let subs = [
            Subtitle(id: "sub-en", language: "en", fileName: "english.srt", url: url1.absoluteString, format: .srt),
            Subtitle(id: "sub-es", language: "es", fileName: "spanish.srt", url: url2.absoluteString, format: .srt),
        ]

        engine.loadExternalSubtitles(subs)

        #expect(engine.subtitleTracks.count == 2)
        #expect(engine.subtitleTracks[0].language == "en")
        #expect(engine.subtitleTracks[1].language == "es")
    }

    @Test @MainActor func selectSubtitleTrackPendingSelectionIsAppliedWhenTracksAppear() throws {
        let engine = VPPlayerEngine()
        let first = try writeTempSRT(content: sampleSRT)
        let second = try writeTempSRT(content: sampleSRT)
        defer {
            try? FileManager.default.removeItem(at: first)
            try? FileManager.default.removeItem(at: second)
        }

        let subtitles = [
            Subtitle(id: "first", language: "en", fileName: "first.srt", url: first.absoluteString, format: .srt),
            Subtitle(id: "second", language: "es", fileName: "second.srt", url: second.absoluteString, format: .srt),
        ]

        engine.selectSubtitleTrack(1)
        engine.loadExternalSubtitles(subtitles)
        engine.updateSubtitleText(at: 2.0)

        #expect(engine.selectedSubtitleTrack == 1)
        #expect(engine.subtitlesEnabled)
        #expect(engine.currentSubtitleText == "Hello, world!")
    }

    @Test @MainActor func loadExternalSubtitlesSkipsUnsupportedFormats() throws {
        let engine = VPPlayerEngine()
        let url = try writeTempSRT(content: sampleSRT)
        defer { try? FileManager.default.removeItem(at: url) }

        let unsupported = Subtitle(
            id: "unsupported",
            language: "en",
            fileName: "movie.txt",
            url: url.absoluteString,
            format: .unknown
        )
        let supported = Subtitle(
            id: "supported",
            language: "en",
            fileName: "movie.srt",
            url: url.absoluteString,
            format: .srt
        )

        engine.loadExternalSubtitles([unsupported, supported])

        #expect(engine.subtitleTracks.count == 1)
        #expect(engine.subtitleTracks[0].name == "movie.srt")
        #expect(engine.subtitlesEnabled)
    }

    @Test @MainActor func missingSubtitleIsNotAdvertisedAsLoaded() {
        let engine = VPPlayerEngine()
        let subtitle = Subtitle(
            id: "bad-url",
            language: "en",
            fileName: "missing.srt",
            url: "file:///nonexistent/path/missing.srt",
            format: .srt
        )

        engine.loadExternalSubtitles([subtitle])

        #expect(engine.subtitleTracks.isEmpty)
        #expect(engine.selectedSubtitleTrack == -1)
        #expect(!engine.subtitlesEnabled)
        engine.updateSubtitleText(at: 0)
        #expect(engine.currentSubtitleText == nil, "Missing file should produce no subtitle cues")
    }

    @Test @MainActor func loadExternalSubtitlesKeepsSubtitlesOffAfterExplicitDisable() throws {
        let engine = VPPlayerEngine()
        let url = try writeTempSRT(content: sampleSRT)
        defer { try? FileManager.default.removeItem(at: url) }

        engine.subtitlesEnabled = true
        engine.currentSubtitleText = "Old text"
        engine.selectSubtitleTrack(-1)

        let subtitle = Subtitle(
            id: "explicit-off",
            language: "en",
            fileName: "movie.srt",
            url: url.absoluteString,
            format: .srt
        )
        engine.loadExternalSubtitles([subtitle])

        #expect(engine.subtitleTracks.count == 1)
        #expect(engine.selectedSubtitleTrack == -1)
        #expect(engine.subtitlesEnabled == false)
        #expect(engine.currentSubtitleText == nil)
    }

    @Test @MainActor func explicitSubtitleDisablePersistsThroughEmptyReload() throws {
        let engine = VPPlayerEngine()
        let url1 = try writeTempSRT(content: sampleSRT)
        let url2 = try writeTempSRT(content: sampleSRT)
        defer {
            try? FileManager.default.removeItem(at: url1)
            try? FileManager.default.removeItem(at: url2)
        }

        let first = Subtitle(
            id: "first",
            language: "en",
            fileName: "first.srt",
            url: url1.absoluteString,
            format: .srt
        )
        let second = Subtitle(
            id: "second",
            language: "en",
            fileName: "second.srt",
            url: url2.absoluteString,
            format: .srt
        )

        engine.loadExternalSubtitles([first])
        engine.selectSubtitleTrack(-1)
        engine.loadExternalSubtitles([])
        engine.loadExternalSubtitles([second])

        #expect(engine.subtitleTracks.count == 1)
        #expect(engine.selectedSubtitleTrack == -1)
        #expect(engine.subtitlesEnabled == false)
    }

    @Test @MainActor func clearSubtitleSelectionDoesNotPersistAsExplicitDisable() throws {
        let engine = VPPlayerEngine()
        let url1 = try writeTempSRT(content: sampleSRT)
        let url2 = try writeTempSRT(content: sampleSRT)
        defer {
            try? FileManager.default.removeItem(at: url1)
            try? FileManager.default.removeItem(at: url2)
        }

        let first = Subtitle(
            id: "first",
            language: "en",
            fileName: "first.srt",
            url: url1.absoluteString,
            format: .srt
        )
        let second = Subtitle(
            id: "second",
            language: "en",
            fileName: "second.srt",
            url: url2.absoluteString,
            format: .srt
        )

        engine.loadExternalSubtitles([first])
        engine.currentTime = 2.0
        engine.clearSubtitleSelection()
        engine.loadExternalSubtitles([second])

        #expect(engine.subtitleTracks.count == 1)
        #expect(engine.selectedSubtitleTrack == 0)
        #expect(engine.subtitlesEnabled == true)
        #expect(engine.currentSubtitleText == "Hello, world!")
    }
}

// MARK: - Subtitle Timing Tests

@Suite("VPPlayerEngine - Subtitle Timing")
struct VPPlayerEngineSubtitleTimingTests {

    private let sampleSRT = """
    1
    00:00:01,000 --> 00:00:04,000
    First cue.

    2
    00:00:05,000 --> 00:00:08,000
    Second cue.

    3
    00:00:10,500 --> 00:00:13,200
    Third cue.
    """

    private func writeTempSRT(content: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("srt")
        try content.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    @MainActor private func loadedEngine() throws -> VPPlayerEngine {
        let engine = VPPlayerEngine()
        let url = try writeTempSRT(content: sampleSRT)
        // Note: file persists for the duration of the test since we don't clean up
        // within this helper. The OS will clean temp files eventually.
        let subtitle = Subtitle(
            id: "timing-test",
            language: "en",
            fileName: "timing.srt",
            url: url.absoluteString,
            format: .srt
        )
        engine.loadExternalSubtitles([subtitle])
        return engine
    }

    @Test @MainActor func updateSubtitleTextShowsCorrectCueAtTime() throws {
        let engine = try loadedEngine()
        engine.updateSubtitleText(at: 2.0)
        #expect(engine.currentSubtitleText == "First cue.")
    }

    @Test @MainActor func updateSubtitleTextShowsSecondCue() throws {
        let engine = try loadedEngine()
        engine.updateSubtitleText(at: 6.0)
        #expect(engine.currentSubtitleText == "Second cue.")
    }

    @Test @MainActor func updateSubtitleTextShowsThirdCue() throws {
        let engine = try loadedEngine()
        engine.updateSubtitleText(at: 11.0)
        #expect(engine.currentSubtitleText == "Third cue.")
    }

    @Test @MainActor func updateSubtitleTextReturnsNilBetweenCues() throws {
        let engine = try loadedEngine()
        engine.updateSubtitleText(at: 4.5) // Gap between cue 1 (ends 4.0) and cue 2 (starts 5.0)
        #expect(engine.currentSubtitleText == nil)
    }

    @Test @MainActor func positiveSubtitleOffsetShowsLaterCueEarly() throws {
        let engine = try loadedEngine()

        engine.subtitleOffset = 1.0
        engine.updateSubtitleText(at: 4.0)

        #expect(engine.currentSubtitleText == "Second cue.")
    }

    @Test @MainActor func negativeSubtitleOffsetShowsEarlierCueLate() throws {
        let engine = try loadedEngine()

        engine.subtitleOffset = -1.0
        engine.updateSubtitleText(at: 4.5)

        #expect(engine.currentSubtitleText == "First cue.")
    }

    @Test @MainActor func negativeAdjustedSubtitleTimeHasNoCue() throws {
        let engine = try loadedEngine()

        engine.subtitleOffset = -5.0
        engine.updateSubtitleText(at: 2.0)

        #expect(engine.currentSubtitleText == nil)
    }

    @Test @MainActor func resetSessionStateClearsSubtitleOffset() throws {
        let engine = try loadedEngine()
        engine.subtitleOffset = 1.5

        engine.resetSessionState()

        #expect(engine.subtitleOffset == 0)
    }

    @Test @MainActor func updateSubtitleTextReturnsNilBeforeFirstCue() throws {
        let engine = try loadedEngine()
        engine.updateSubtitleText(at: 0.5) // Before first cue starts at 1.0
        #expect(engine.currentSubtitleText == nil)
    }

    @Test @MainActor func updateSubtitleTextReturnsNilAfterLastCue() throws {
        let engine = try loadedEngine()
        engine.updateSubtitleText(at: 20.0) // After last cue ends at 13.2
        #expect(engine.currentSubtitleText == nil)
    }

    @Test @MainActor func subtitleTextSurvivesSeek() throws {
        let engine = try loadedEngine()

        // "Play" to second cue
        engine.updateSubtitleText(at: 6.0)
        #expect(engine.currentSubtitleText == "Second cue.")

        // "Seek" back to first cue
        engine.updateSubtitleText(at: 2.0)
        #expect(engine.currentSubtitleText == "First cue.")

        // "Seek" forward to third cue
        engine.updateSubtitleText(at: 11.0)
        #expect(engine.currentSubtitleText == "Third cue.")
    }

    @Test @MainActor func subtitleTextClearsWhenTrackDisabled() throws {
        let engine = try loadedEngine()
        engine.updateSubtitleText(at: 2.0)
        #expect(engine.currentSubtitleText == "First cue.")

        engine.selectSubtitleTrack(-1)
        #expect(engine.currentSubtitleText == nil)
    }

    @Test @MainActor func subtitleTextReturnsNilWhenNoTrackSelected() {
        let engine = VPPlayerEngine()
        engine.updateSubtitleText(at: 5.0)
        #expect(engine.currentSubtitleText == nil)
    }

    @Test @MainActor func subtitleTextAtExactBoundary() throws {
        let engine = try loadedEngine()

        // At exact start time
        engine.updateSubtitleText(at: 1.0)
        #expect(engine.currentSubtitleText == "First cue.")

        // At exact end time
        engine.updateSubtitleText(at: 4.0)
        #expect(engine.currentSubtitleText == nil)
    }
}
