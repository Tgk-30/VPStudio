import Foundation
import Testing
@testable import VPStudio

@Suite("TTML timed inline dialogue")
@MainActor
struct TTMLInlineTimingTests {
    @Test(arguments: ["ttml", "dfxp"])
    func nestedDialogueAndBreaksReachTheWindowAndNativeSchedule(_ ext: String) async throws {
        let body = """
            <body begin="1s" end="10s"><div begin="1s" end="8s">
              <p begin="1s" end="6s">Platform <span begin="1s" dur="3s">two<span begin="1s" end="2s"><br/>Board &amp; wait.</span></span> now.</p>
            </div></body>
            """
        let subtitle = try await file(body, ext: ext) { try await ExternalSubtitleFileImportTransaction.prepareFile($0) }
        let cues = subtitle.timeline.cues
        let expected = ["Platform now.", "Platform two now.", "Platform two\nBoard & wait. now.",
                        "Platform two now.", "Platform now."]
        #expect(subtitle.subtitle.format == .ttml && subtitle.subtitle.url.isEmpty)
        #expect(cues.map(\.text) == expected)
        #expect(cues.map(\.startTime) == [3, 4, 5, 6, 7])
        #expect(cues.map(\.endTime) == [4, 5, 6, 7, 8])
        let schedule = try NativeLoadedTextTrack(cues: cues, duration: 9, offset: 0.25)
        let samples = schedule.samples.filter { !$0.text.isEmpty }
        #expect(samples.map(\.text) == expected)
        #expect(samples.map(\.start) == [165_000, 225_000, 285_000, 345_000, 405_000])
        #expect(samples.map(\.end) == [225_000, 285_000, 345_000, 405_000, 465_000])
        // Walk the schedule out of order as a backward seek would.
        for (time, expected) in [(7.75, "Platform now."), (8, nil), (5, expected[2]),
                                 (4, expected[1]), (2.999, nil), (6, expected[3])] as [(Double, String?)] {
            #expect(subtitle.timeline.frame(at: time)?.text == expected)
        }
    }

    @Test(arguments: ["", " end=\"12s\""])
    func paragraphCanEndAtItsLastFiniteSpanAndAdvanceTheSequence(_ bodyAttributes: String) throws {
        let body = """
            <body\(bodyAttributes)><div timeContainer="seq">
              <p>
                <span begin="1s" end="2s" xml:space="preserve">Café  東京</span>
                <span begin="3s" dur="1s">Next line</span>
              </p>
              <p dur="1s">After the timed spans</p>
            </div></body>
            """
        let cues = try TTMLSubtitleParser.parse(document(body))
        #expect(cues.map(\.startTime) == [1, 3, 4])
        #expect(cues.map(\.endTime) == [2, 4, 5])
        #expect(cues.map(\.text) == ["Café  東京", "Next line", "After the timed spans"])
        #expect(SubtitleParser.activeText(at: 2.75, in: cues) == nil)
    }

    @Test func untimedBreaksAndTextKeepTheirParentIntervalAndWhitespace() throws {
        let body = """
            <body end="8s"><div><p begin="2s" end="7s">
              Speaker <span><span begin="1s" end="2s">from &lt;North&gt;</span><br/></span>
              <span xml:space="preserve">Café  東京</span>
            </p></div></body>
            """
        let cues = try TTMLSubtitleParser.parse(document(body))
        #expect(cues.map(\.startTime) == [2, 3, 4])
        #expect(cues.map(\.endTime) == [3, 4, 7])
        #expect(cues.map(\.text) == ["Speaker\nCafé  東京", "Speaker from <North>\nCafé  東京", "Speaker\nCafé  東京"])
    }

    @Test func blankParagraphsDoNotRejectLaterKnownDialogue() throws {
        let body = """
            <body><div><p>&#160;<br/></p><p begin="1s" end="2s">Known interval</p></div></body>
            """
        let cues = try TTMLSubtitleParser.parse(document(body))
        #expect(cues.map(\.text) == ["Known interval"])
        #expect(cues.map(\.startTime) == [1])
        #expect(cues.map(\.endTime) == [2])
    }

    @Test func overlappingSpansAreComposedAndClippedToTheParentInAuthoredOrder() throws {
        let body = """
            <body><div><p begin="2s" end="6s"><span begin="1s" dur="4s">First </span><span begin="2s" end="5s">Second<span begin="8s">not visible</span></span></p>
            <p begin="7s" end="9s"><span end="1s">Same</span><span begin="1s">Same</span></p></div></body>
            """
        let cues = try TTMLSubtitleParser.parse(document(body))
        #expect(cues.map(\.startTime) == [3, 4, 7])
        #expect(cues.map(\.endTime) == [4, 6, 9])
        #expect(cues.map(\.text) == ["First", "First Second", "Same"])
    }

    @Test(arguments: ["ttml", "dfxp"])
    func inlineSequencesPreserveTheirGapsAndClipAtTheParagraphEnd(_ ext: String) async throws {
        let body = """
            <body begin="2s" end="9s"><div begin="500ms">
              <p begin="500ms" dur="5s" timeContainer="seq">
                Anonymous dialogue <span>Untimed span</span>
                <span dur="1s">Platform <br/>clear.</span>
                <span begin="500ms" dur="2s" timeContainer="seq">
                  <span dur="500ms">Route A</span><br/>
                  <span begin="250ms" dur="250ms">Route B</span>
                </span>
                <span dur="2s">Next stop.</span>
                <span dur="1s">Outside the paragraph</span>
              </p>
            </div></body>
            """
        let prepared = try await file(body, ext: ext) { try await ExternalSubtitleFileImportTransaction.prepareFile($0) }
        let cues = prepared.timeline.cues
        let words = ["Platform\nclear.", "Route A", "Route B", "Next stop."]
        #expect(cues.map(\.text) == words)
        #expect(cues.map(\.startTime) == [3, 4.5, 5.25, 6.5])
        #expect(cues.map(\.endTime) == [4, 5, 5.5, 8])
        for (time, text) in [(8, nil), (7.99, words[3]), (5.5, nil), (5.25, words[2]),
                             (5, nil), (4.5, words[1]), (4, nil), (3, words[0]), (2.99, nil)] as [(Double, String?)] {
            #expect(prepared.timeline.frame(at: time)?.text == text)
        }
        let native = try NativeLoadedTextTrack(cues: cues, duration: 9, offset: 0.25)
        let samples = native.samples.filter { !$0.text.isEmpty }
        #expect(samples.map(\.text) == words)
        #expect(samples.map(\.start) == [165_000, 255_000, 300_000, 375_000])
        #expect(samples.map(\.end) == [225_000, 285_000, 315_000, 465_000])
    }

    @Test func implicitlyTimedInlineSequenceAdvancesTheNextParagraph() throws {
        let body = """
            <body><div timeContainer="seq">
              <p begin="1s" timeContainer="seq">
                Untimed text
                <span timeContainer="seq">
                  <span dur="1s">First</span>
                  <span begin="500ms" end="1s">Second</span>
                </span>
                <span dur="500ms">Third</span>
              </p>
              <p dur="1s">Next paragraph</p>
            </div></body>
            """
        let cues = try TTMLSubtitleParser.parse(document(body))
        #expect(cues.map(\.text) == ["First", "Second", "Third", "Next paragraph"])
        #expect(cues.map(\.startTime) == [1, 2.5, 3, 3.5])
        #expect(cues.map(\.endTime) == [2, 3, 3.5, 4.5])
    }

    @Test func aTooComplexParagraphNeverCommitsAPartialReplacement() async throws {
        let runs = (0...256).map { "<span begin=\"\($0)s\" dur=\"1s\">cue</span>" }.joined()
        let body = "<body><div><p end=\"1s\">Earlier dialogue</p><p end=\"400s\">\(runs)</p></div></body>"
        try await file(body, ext: "ttml") { url in
            var count = 0
            await #expect(throws: ExternalSubtitlePreparationError.tooLarge) {
                try await ExternalSubtitleFileImportTransaction.validateAndCommit(url, isCurrent: { true }) { _ in count += 1 }
            }
            #expect(count == 0 && FileManager.default.fileExists(atPath: url.path))
        }
    }

    private func document(_ body: String) -> String { "<tt xmlns=\"http://www.w3.org/ns/ttml\">\(body)</tt>" }

    private func file<T>(_ body: String, ext: String, _ read: (URL) async throws -> T) async throws -> T {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).en.\(ext)")
        try Data(document(body).utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        return try await read(url)
    }
}
