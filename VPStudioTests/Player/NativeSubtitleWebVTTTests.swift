import Foundation
import CryptoKit
import Testing
@testable import VPStudio

@Suite("Native authored WebVTT segments")
struct NativeSubtitleWebVTTTests {
    typealias Cue = NativeSubtitleCue
    typealias VTT = NativeSubtitleWebVTT

    @Test func coldSeekIncludesTheAuthoredSpanningCueWithoutInventingItsEnd() throws {
        let cues = [cue(183, 3_700, "cue 1"), cue(4_183, 3_700, "cue 2"), cue(8_183, 3_700, "cue 3")]
        let data = try VTT.data(cues: cues, intervalStartMilliseconds: 6_083, intervalEndMilliseconds: 7_083)
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains("X-TIMESTAMP-MAP=LOCAL:00:00:06.083,MPEGTS:547470"))
        #expect(text.contains("00:00:04.183 --> 00:00:07.883\ncue 2"))
        #expect(!text.contains("cue 1") && !text.contains("cue 3"))
        let next = String(decoding: try VTT.data(cues: cues, intervalStartMilliseconds: 7_083, intervalEndMilliseconds: 8_083), as: UTF8.self)
        #expect(text.components(separatedBy: "\n")[3] == next.components(separatedBy: "\n")[3])
    }

    @Test func segmentIntersectionsUseExclusiveCueEndsAndDoNotResurrectExpiredText() throws {
        let text = String(decoding: try VTT.data(cues: [cue(0, 1_000, "expired"), cue(2_000, 1_000, "future")],
            intervalStartMilliseconds: 1_000, intervalEndMilliseconds: 2_000), as: UTF8.self)
        #expect(!text.contains("expired") && !text.contains("future"))
        #expect(text.hasPrefix("WEBVTT\n"))
    }

    @Test func preservesBasicEmphasisUnicodeAndEntitiesWithoutMarkupInjection() throws {
        let source = "<i>Français</i> &amp; 日本語 <b>bold</b><br>1 < 3 & 4 > 2"
        let text = String(decoding: try VTT.data(cues: [cue(0, 1_000, source)], intervalStartMilliseconds: 0, intervalEndMilliseconds: 1_000), as: UTF8.self)
        #expect(text.contains("<i>Français</i> &amp; 日本語 <b>bold</b>\n1 &lt; 3 &amp; 4 &gt; 2"))
        #expect(!text.contains("&amp;amp;"))
    }

    @Test func unsupportedOrUnbalancedStylingIsNotSilentlyRemoved() {
        for text in ["<font color='red'>styled</font>", "<script>bad</script>", "<b><i>bad</b></i>", "<u>unclosed", "line\n\nline", "bad\0text", "\nleading", "trailing<br>", "&#0;", "&#xD800;"] {
            #expect(throws: VTT.Failure.unsupportedMarkup) { try VTT.data(cues: [cue(0, 1_000, text)], intervalStartMilliseconds: 0, intervalEndMilliseconds: 1_000) }
        }
    }

    @Test func numericAndQuoteEntitiesKeepTheirMeaningInsteadOfDisplayingTheirEncoding() throws {
        let text = String(decoding: try VTT.data(cues: [cue(0, 1_000, "Caf&#xE9; &quot;A&#39; &apos; &#38; &#60; &#62;")], intervalStartMilliseconds: 0, intervalEndMilliseconds: 1_000), as: UTF8.self)
        #expect(text.contains("Café \"A' ' &amp; &lt; &gt;"))
        #expect(!text.contains("&amp;#"))
    }

    @Test func duplicateWordsAtDifferentTimesHaveDistinctStableCueIdentities() throws {
        let text = String(decoding: try VTT.data(cues: [cue(0, 500, "same"), cue(500, 500, "same")], intervalStartMilliseconds: 0, intervalEndMilliseconds: 1_000), as: UTF8.self)
        let identifiers = text.components(separatedBy: "\n").filter { $0.hasPrefix("vp-") }
        #expect(identifiers.count == 2 && Set(identifiers).count == 2)
    }

    @Test func blendedCuesPreserveDifferentPlacementAndKeepOneIdentityAcrossASeam() throws {
        let first = cue(1_750, 1_200, "same")
        let marked = try NativeWebVTTCue(identifier: "same-id", settings: "line:0%", text: "same")
        let second = Cue(trackIndex: 4, start: first.start, duration: first.duration, timeBase: first.timeBase,
                         text: marked.text, webVTT: marked)
        func interval(_ cues: [Cue], _ start: Int64, _ end: Int64) -> NativeSubtitleInterval {
            .init(cues: cues, startMilliseconds: start, endMilliseconds: end, clockOffsetSeconds: 0)
        }
        let left = try interval([first], 0, 2_000).addingForcedCues(from: interval([second], 0, 2_000))
        let right = try interval([first], 2_000, 4_000).addingForcedCues(from: interval([second], 2_000, 4_000))
        let firstText = String(decoding: try VTT.data(cues: left.cues, intervalStartMilliseconds: 0,
                                                   intervalEndMilliseconds: 2_000), as: UTF8.self)
        let secondText = String(decoding: try VTT.data(cues: right.cues, intervalStartMilliseconds: 2_000,
                                                    intervalEndMilliseconds: 4_000), as: UTF8.self)
        let forcedID = try #require(firstText.split(separator: "\n").first { $0.hasPrefix("vp-4-1750-2950-") })
        #expect(secondText.split(separator: "\n").contains(forcedID))
        #expect(firstText.contains("00:00:01.750 --> 00:00:02.950 line:0%"))
        #expect(left.cues.count == 2 && !firstText.contains("same-id"))
        #expect(throws: VTT.Failure.invalidTiming) {
            try interval([first], 0, 2_000).addingForcedCues(from: interval([second], 2_000, 4_000))
        }
    }

    @Test func importedEntitiesAndContainerTicksDoNotDuplicateTheSameVisibleLine() throws {
        let imported = cue(250, 750, "FISH &amp; CHIPS")
        let embedded = Cue(trackIndex: 4, start: 22_500, duration: 67_500,
                           timeBase: .init(numerator: 1, denominator: 90_000), text: "FISH & CHIPS")
        func window(_ cue: Cue) -> NativeSubtitleInterval {
            .init(cues: [cue], startMilliseconds: 0, endMilliseconds: 2_000, clockOffsetSeconds: 0)
        }
        let result = try window(imported).addingForcedCues(from: window(embedded))
        #expect(result.cues.map(\.trackIndex) == [3])
        let published = try VTT.data(cues: result.cues, intervalStartMilliseconds: 0, intervalEndMilliseconds: 2_000)
        #expect(SubtitleParser.parseVTT(String(decoding: published, as: UTF8.self)).map(\.text) == ["FISH & CHIPS"])
    }

    @Test func timestampMapWrapAndLargeValuesStayBounded() throws {
        let start: Int64 = 100_000_000
        let text = String(decoding: try VTT.data(cues: [cue(start, 1_000, "long movie")], intervalStartMilliseconds: start, intervalEndMilliseconds: start + 1_000), as: UTF8.self)
        #expect(text.contains("LOCAL:27:46:40.000,MPEGTS:410065408"))
        #expect(throws: VTT.Failure.invalidTiming) { try VTT.data(cues: [cue(Int64.max, 1, "overflow")], intervalStartMilliseconds: 0, intervalEndMilliseconds: 1_000) }
        #expect(throws: VTT.Failure.tooLarge) { try VTT.data(cues: [cue(0, 1_000, String(repeating: "x", count: 32_769))], intervalStartMilliseconds: 0, intervalEndMilliseconds: 1_000) }
    }

    private func cue(_ start: Int64, _ duration: Int64, _ text: String) -> Cue {
        Cue(trackIndex: 3, start: start, duration: duration, timeBase: .init(numerator: 1, denominator: 1_000), text: text)
    }
}

#if DEBUG && targetEnvironment(simulator)
@Suite("Bounded native subtitle resource diagnostics")
struct NativeCaptionResourceTraceTests {
    typealias Trace = NativeCaptionResourceTrace

    @Test func recordsRealIntervalsAndDigestsWithoutCaptionOrAuthorizationText() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let text = "owned-private-caption"
        let cue = NativeMediaRemuxProducer.SubtitleCue(trackIndex: 3, start: 50_000, duration: 5_000,
            timeBase: .init(numerator: 1, denominator: 1_000), text: text)
        let bytes = try NativeSubtitleWebVTT.data(cues: [cue], intervalStartMilliseconds: 50_000, intervalEndMilliseconds: 52_000)
        let trace = Trace(owner: .transport, enabled: true, directory: directory)
        trace.record(.subtitle(track: 3, sequence: 25), phase: .bodyProcessed, bytes: bytes,
            requestID: UUID(), bodyRange: 0..<bytes.count)
        let file = try Data(contentsOf: #require(trace.fileURL))
        let record = try #require(JSONSerialization.jsonObject(with: file) as? [String: Any])
        #expect(record["phase"] as? Int == 4)
        #expect(record["bytes"] as? Int == bytes.count)
        #expect(record["bodyEnd"] as? Int == bytes.count)
        #expect(record["sha256"] as? String == SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined())
        let cues = try #require(record["cues"] as? [[String: Any]])
        #expect(cues.count == 1)
        #expect(cues[0]["startMilliseconds"] as? Int == 50_000)
        #expect(cues[0]["endMilliseconds"] as? Int == 55_000)
        #expect(cues[0]["textSHA256"] as? String == SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined())
        let encoded = String(decoding: file, as: UTF8.self)
        for forbidden in [text, "127.0.0.1", "Authorization", "WEBVTT", "X-TIMESTAMP-MAP"] {
            #expect(!encoded.contains(forbidden))
        }
    }

    @Test func disabledNonCaptionOversizedAndHeadBodyEventsCreateNoFile() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let disabled = Trace(owner: .generation, enabled: false, directory: directory)
        disabled.record(.subtitle(track: 1, sequence: 0), phase: .generated, bytes: Data())
        #expect(disabled.fileURL == nil)
        let trace = Trace(owner: .transport, enabled: true, directory: directory)
        trace.record(.master, phase: .response, bytes: Data())
        trace.record(.subtitle(track: 1, sequence: 0), phase: .bodyProcessed, bytes: Data(), isHead: true)
        trace.record(.subtitle(track: 1, sequence: 0), phase: .response, bytes: Data(count: 512 * 1_024 + 1))
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }

    @Test func concurrentEventsStayBoundedAndEachJSONRecordIsComplete() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let trace = Trace(owner: .transport, enabled: true, directory: directory)
        DispatchQueue.concurrentPerform(iterations: 300) { index in
            trace.record(.subtitle(track: 3, sequence: index), phase: .headerProcessed, bytes: Data("WEBVTT\n\n".utf8), status: 200)
        }
        let lines = try String(contentsOf: #require(trace.fileURL), encoding: .utf8).split(separator: "\n")
        #expect(lines.count == 128)
        let ordinals = try lines.map { line in
            let record = try #require(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
            return try #require(record["ordinal"] as? Int)
        }
        #expect(Set(ordinals) == Set(1...128))
    }

    @Test func overlappingCueSamplingIsExplicitRatherThanAnImplicitCompletenessClaim() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cues = (0..<70).map { index in
            NativeMediaRemuxProducer.SubtitleCue(trackIndex: 3, start: 50_000, duration: 5_000,
                timeBase: .init(numerator: 1, denominator: 1_000), text: "cue \(index)")
        }
        let bytes = try NativeSubtitleWebVTT.data(cues: cues, intervalStartMilliseconds: 50_000, intervalEndMilliseconds: 52_000)
        let trace = Trace(owner: .generation, enabled: true, directory: directory)
        trace.record(.subtitle(track: 3, sequence: 25), phase: .generated, bytes: bytes)
        let file = try #require(trace.fileURL)
        let data = try Data(contentsOf: file)
        let record = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(record["cueCount"] as? Int == 70)
        #expect(record["cueSampleTruncated"] as? Bool == true)
        #expect((record["cues"] as? [[String: Any]])?.count == 64)
    }
}
#endif
