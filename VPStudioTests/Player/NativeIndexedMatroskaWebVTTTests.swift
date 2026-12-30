import Foundation
import Libavcodec
import Libavformat
import Testing
@testable import VPStudio

@Suite("Indexed Matroska WebVTT captions")
struct NativeIndexedMatroskaWebVTTTests {
    typealias Catalog = NativeMatroskaCueCatalog
    typealias Producer = NativeMediaRemuxProducer

    @Test func legacyWebMMappingStillUsesItsAbsoluteInlineClock() async throws {
        try await Task.detached {
            let media = try makePlan(file(legacy: true))
            let interval = try media.plan.subtitleInterval(track: 1, interval: 2..<4, from: CaptionMemoryReader(media.bytes))
            #expect(media.packetCaptionIndices.contains(1))
            #expect(String(decoding: try serialized(interval), as: UTF8.self).contains("Light <00:00:02.200><b>ahead</b>"))
        }.value
    }

    @Test func indexedMappingsProduceIdenticalVideoAndRestoreTheSpanningCaption() async throws {
        try await Task.detached {
            let standard = try makePlan(file(legacy: false))
            let legacy = try makePlan(file(legacy: true))
            #expect(standard.plan.boundaries == [0, 2, 4, 6])
            #expect(standard.plan.manifest.tracks.map(\.codec) == [.h264, .webVTT, .subRip])
            #expect(standard.plan.matroskaCatalog?.tracks.map(\.number) == [1, 4, 9])
            #expect(standard.plan.manifest.tracks.allSatisfy { !$0.codec.isAudio })
            #expect(standard.plan.manifest.tracks[1].language == "eng")
            #expect(standard.plan.manifest.tracks[1].title == "English SDH")
            #expect(standard.plan.manifest.tracks[1].isAccessibilityCaption)
            #expect(!standard.plan.manifest.tracks[1].isDefault && !standard.plan.manifest.tracks[1].isForced)
            #expect(standard.plan.initializations[0] == legacy.plan.initializations[0])
            #expect(!standard.videoFragments.isEmpty && standard.videoFragments == legacy.videoFragments)
            #expect(!standard.packetCaptionIndices.contains(1) && legacy.packetCaptionIndices.contains(1))
            #expect(standard.packetCaptionIndices.contains(2))
            let master = String(decoding: try #require(standard.plan.playlists[.master]), as: UTF8.self)
            #expect(master.contains("English SDH") && master.contains("French") && master.contains("SUBTITLES"))
            #expect(master.contains("public.accessibility.transcribes-spoken-dialog"))

            let cold = try runProducer(standard.bytes, catalog: try #require(standard.plan.matroskaCatalog), start: 2)
            #expect(cold.manifest.decodeAnchorSourceTime == 2)
            #expect(!cold.fragments.isEmpty)
            #expect(!cold.packetCaptionIndices.contains(1) && cold.packetCaptionIndices.contains(2))
            let reader = CaptionMemoryReader(standard.bytes)
            _ = try reader.seek(to: 17, relativeTo: SEEK_SET)
            for bounds in [2.0..<4.0, 4.0..<6.0, 0.0..<2.0, 2.0..<4.0] {
                let new = try standard.plan.subtitleInterval(track: 1, interval: bounds, from: reader)
                let old = try legacy.plan.subtitleInterval(track: 1, interval: bounds, from: CaptionMemoryReader(legacy.bytes))
                #expect(try serialized(new) == serialized(old))
                if bounds.lowerBound == 2 {
                    let vtt = String(decoding: try serialized(new), as: UTF8.self)
                    #expect(vtt.contains("sign-42\n00:00:01.500 --> 00:00:02.700 line:10%,start position:25%,line-left align:left"))
                    #expect(vtt.contains("Light <00:00:02.200><b>ahead</b>"))
                    #expect(!vtt.contains("NOTE") && !vtt.contains("First signal") && !vtt.contains("Last signal"))
                    #expect(new.cues.count == 1)
                    let french = try standard.plan.subtitleInterval(track: 2, interval: bounds, from: reader)
                    #expect(String(decoding: try serialized(french), as: UTF8.self).contains("Repere francais"))
                }
                #expect(try reader.seek(to: 0, relativeTo: SEEK_CUR) == 17)
            }
        }.value
    }

    @Test func relativeCueTimestampKeepsTheSameEpochAcrossAColdRequestAndAnAuthoredGap() async throws {
        try await Task.detached {
            let bytes = try file(legacy: false)
            let reader = CaptionMemoryReader(bytes)
            let catalog = try Catalog.read(from: reader)
            let cues = catalog.cues.filter { $0.trackNumber == 4 }
            #expect(cues.map(\.start) == [250, 1_500, 4_200] && cues.map(\.duration) == [850, 1_200, 1_100])
            #expect(cues[1].relativeOffset != nil, "The authored index omits this field; the BlockGroup supplies it.")
            let shifted = try catalog.webVTT(trackNumber: 4, sourceStart: 2_000, sourceEnd: 2_600,
                timestampShiftMicroseconds: 83_000, from: reader)
            let caption = String(decoding: shifted, as: UTF8.self)
            #expect(caption.contains("LOCAL:00:00:02.083,MPEGTS:187470"))
            #expect(caption.contains("00:00:01.583 --> 00:00:02.783"))
            #expect(caption.contains("Light <00:00:02.283><b>ahead</b>"))
            let gap = try catalog.subtitleInterval(trackNumber: 4, sourceStart: 2_700, sourceEnd: 4_200,
                timestampShiftMicroseconds: 83_000, from: reader)
            #expect(gap.cues.isEmpty)
        }.value
    }

    @Test(arguments: [false, true])
    func authorStyleHeadersDoNotRefuseAnOtherwisePlayableMovie(bold: Bool) async throws {
        try await Task.detached {
            let original = try makePlan(file(legacy: false))
            var variant = original.bytes
            // Identical length preserves all actual EBML and seek offsets.
            let comment = try #require(variant.range(of: Data("NOTE header note is not on screen.".utf8)))
            let css = bold ? "STYLE\n::cue{font-weight:bold}" : "STYLE\n::cue{color:orange}"
            let padding = comment.count - css.utf8.count
            try #require(padding >= 0)
            variant.replaceSubrange(comment, with: Data((css + String(repeating: " ", count: padding)).utf8))
            let styled = try makePlan(variant)
            #expect(styled.plan.manifest.tracks.allSatisfy { !$0.codec.isAudio })
            #expect(styled.plan.initializations[0] == original.plan.initializations[0])
            #expect(styled.videoFragments == original.videoFragments)
            let interval = try styled.plan.subtitleInterval(track: 1, interval: 2..<4, from: CaptionMemoryReader(variant))
            let document = String(decoding: try serialized(interval), as: UTF8.self)
            let expected = bold ? "<b>Light </b><00:00:02.200><b>ahead</b>" : "Light <00:00:02.200><b>ahead</b>"
            #expect(document.contains(expected))
            #expect(!document.contains("STYLE") && !document.contains("::cue") && !document.contains("orange"))
            #expect(document.contains("sign-42\n00:00:01.500 --> 00:00:02.700"))
            let cue = try #require(interval.cues.first)
            let visible = try #require(NativeWindowCaptionContent.StyledCue(payload: cue.text,
                settings: cue.webVTT?.settings ?? "", visibleText: "Light ahead", isWebVTT: true))
            #expect(visible.placement?.y == 0.1)
            #expect(visible.runs.first?.emphasis == (bold ? .bold : []))
        }.value
    }

    @Test func portableHeaderAppliesOnlyBoundedEmphasisWithoutForwardingCSS() throws {
        let header = try #require(NativeWebVTTCue.MatroskaHeader(Data("""
        WEBVTT

        STYLE
        @import "https://example.invalid/no-style";
        ::cue { /* real comment */ font-style: italic; background-image: url("https://example.invalid/never/*;text-decoration:underline"); }
        ::cue(.sign) { font-weight: bold; text-decoration: underline; }
        @media print { ::cue { font-style: normal; } ::cue { font-weight: bold; } }
        ::cue(.quiet) { font-style: normal; }

        REGION
        id:outside
        width:30%

        NOTE ::cue { text-decoration: underline; }
        """.utf8)))
        let original = try NativeWebVTTCue(identifier: "scene", settings: nil,
            text: "<v A>Hey <c.sign><b>sign</b></c> <c.quiet>quiet</c>")
        let styled = header.applying(to: original)
        #expect(styled.identifier == "scene")
        #expect(!styled.text.contains("never") && !styled.text.contains("::cue"))
        let visible = try #require(NativeWindowCaptionContent.StyledCue(payload: styled.text,
            settings: "", visibleText: "A: Hey sign quiet", isWebVTT: true))
        #expect(visible.runs.contains { $0.text == "sign" && $0.emphasis == [.bold, .italic, .underline] })
        #expect(visible.runs.last?.text == "quiet" && visible.runs.last?.emphasis.isEmpty == true)
        let ruby = try NativeWebVTTCue(identifier: nil, settings: nil, text: "<ruby>山<rt>やま</rt></ruby>")
        #expect(header.applying(to: ruby).text == "<i><ruby>山<rt>やま</rt></ruby></i>")

        let maximum = try NativeWebVTTCue(identifier: nil, settings: nil, text: String(repeating: "a", count: 32_766))
        #expect(header.applying(to: maximum) == maximum, "Keep text if adding formatting exceeds the cue budget.")
        let unknown = try NativeWebVTTCue(identifier: nil, settings: nil, text: "Hello <unknown>world")
        #expect(header.applying(to: unknown) == unknown)
        for invalid in ["WEBVTT\nX-TIMESTAMP-MAP=LOCAL:00:00:00.000,MPEGTS:9999\n\n",
                        "WEBVTT\n\n00:00:00.000 --> 00:00:01.000\nInjected",
                        "WEBVTT\n\nSTYLE\nfont-weight:bold", "WEBVTT\n\nNOTE \u{0000}"] {
            #expect(NativeWebVTTCue.MatroskaHeader(Data(invalid.utf8)) == nil)
        }
        #expect(NativeWebVTTCue.MatroskaHeader(Data(repeating: 65, count: 64 * 1_024 + 1)) == nil)
    }

    @Test func incompleteAuthorStylesDoNotDelayOrModifyDialogue() throws {
        let body = "WEBVTT\n\nSTYLE\n" + String(repeating: "/*a", count: 20_000)
        let header = try #require(NativeWebVTTCue.MatroskaHeader(Data(body.utf8)))
        let cue = try NativeWebVTTCue(identifier: nil, settings: nil, text: "Keep this dialogue.")
        #expect(header.applying(to: cue) == cue)
    }

    @Test func productionSessionAuthorsTwoTracksAndWindowCaptionFromTheSavedPosition() async throws {
        let bytes = try file(legacy: false)
        let session = try NativeMediaVODSession(maximumVideoLookahead: 0) { _ in CaptionMemoryReader(bytes) }
        defer { session.stop() }
        // Construct and inspect the HLS resources without connecting a
        // player to the loopback endpoint or starting any media transport.
        let url = try await session.start(preparingSourceTime: 2.125)
        #expect(url.host == "127.0.0.1" && url.lastPathComponent == "master.m3u8")
        #expect(session.authoredSourceDuration == 6)
        #expect(session.authoredRenditionCounts?.audio == 0 && session.authoredRenditionCounts?.text == 2)
        #expect(session.snapshot.videoEncodingAttempts == 0)
        let window = try #require(session.captionWindow(track: 1, at: 2.125))
        #expect(window.sequence == 1)
        #expect(try await session.loadCaptionWindow(window))
        let active = try #require(session.captionPresentation(track: 1, at: 2.125))
        #expect(active.text == "Light ahead" && active.sequence == 1)
        let sign = try #require(active.content?.positioned.first)
        #expect(sign.placement.x == 0.25 && sign.placement.y == 0.1)
        #expect(sign.runs.contains { $0.text == "ahead" && $0.emphasis.contains(.bold) })
        #expect(session.captionPresentation(track: 1, at: 2.7)?.text == nil)
        #expect(session.captionPresentation(track: 2, at: 2.125) == nil)
        let frenchWindow = try #require(session.captionWindow(track: 2, at: 2.125))
        #expect(try await session.loadCaptionWindow(frenchWindow))
        #expect(session.captionPresentation(track: 2, at: 2.125)?.text == "Repere francais")
        #expect(try await session.resource(.subtitle(track: 1, sequence: 2)).range(of: Data("Last signal".utf8)) != nil)
        let copy = try await session.prepareEmbeddedTextCopy(track: 1)
        #expect(copy.cues.map(\.startTime) == [0.25, 1.5, 4.2])
        #expect(copy.cues[1].text == "Light ahead")
    }

    @Test func windowFormattingSkipsOnlyValidatedWebVTTTimeMarkers() throws {
        let settings = "line:10%,start position:25%,line-left align:left"
        let capture = try #require(NativeWindowCaptionContent.StyledCue(
            payload: "<i>One <00:02.200>word</i>", settings: settings, visibleText: "One word", isWebVTT: true))
        #expect(capture.runs == [.init(text: "One word", emphasis: .italic)] && capture.placement?.y == 0.1)
        for marker in ["0:02.200", "00:60.200", "99:99.000", "00:02.20", "００:０２.２００", "00:02.200 class"] {
            #expect(NativeWindowCaptionContent.StyledCue(payload: "<i>One <\(marker)>word</i>",
                settings: settings, visibleText: "One word", isWebVTT: true) == nil)
        }
        #expect(NativeWindowCaptionContent.StyledCue(payload: "<i>One <00:02.200>word</i>",
            settings: settings, visibleText: "One word", isSubRip: true) == nil)
    }

    @Test func malformedOrUnownedCaptionMetadataCannotBePublished() async throws {
        try await Task.detached {
            let original = try file(legacy: false)
            let proof = try Catalog.read(from: CaptionMemoryReader(original))
            var mismatched = original
            let headerName = try #require(mismatched.range(of: Data("WEBVTT sample".utf8)))
            mismatched.replaceSubrange(headerName, with: Data("WEBVTT edited".utf8))
            #expect(throws: Producer.Failure.unsupportedTracks) {
                try runProducer(mismatched, catalog: proof, start: 0)
            }
            var css = original
            let comment = Data("NOTE header note is not on screen.".utf8)
            let beginning = try #require(css.range(of: comment)).lowerBound
            css.replaceSubrange(beginning..<(beginning + 6), with: Data("STYLE\n".utf8))
            #expect(throws: Catalog.Failure.unsupported) { try Catalog.read(from: CaptionMemoryReader(css)) }

            var wrongAddition = original
            let metadata = try #require(wrongAddition.range(of: Data([0xee, 0x81, 0x01])))
            wrongAddition[metadata.upperBound - 1] = 2
            let reader = CaptionMemoryReader(wrongAddition)
            let catalog = try Catalog.read(from: reader)
            _ = try reader.seek(to: 9, relativeTo: SEEK_SET)
            #expect(throws: Catalog.Failure.unsupported) {
                try catalog.webVTT(trackNumber: 4, sourceStart: 2_000, sourceEnd: 2_400,
                    timestampShiftMicroseconds: 0, from: reader)
            }
            #expect(try reader.seek(to: 0, relativeTo: SEEK_CUR) == 9)
        }.value
    }

    private func file(legacy: Bool) throws -> Data {
        let name = legacy ? "NativeIndexedLegacyWebVTTSilent" : "NativeIndexedMatroskaWebVTTSilent"
        let directory = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
        let url = Bundle(for: CaptionFixtureMarker.self).url(forResource: name, withExtension: "mkv")
            ?? directory.appendingPathComponent("Fixtures/NativeMedia/\(name).mkv")
        return try Data(contentsOf: url)
    }

    private func makePlan(_ bytes: Data) throws -> (plan: NativeMediaVODPlan, bytes: Data,
                                                   videoFragments: [Data], packetCaptionIndices: Set<Int32>) {
        let catalog = try Catalog.read(from: CaptionMemoryReader(bytes))
        let run = try runProducer(bytes, catalog: catalog, start: 0)
        return (try NativeMediaVODPlan(catalog: catalog, manifest: run.manifest, initializations: run.initializations,
            frameDuration: 0.04), bytes, run.fragments, run.packetCaptionIndices)
    }

    private func runProducer(_ bytes: Data, catalog: Catalog, start: Double) throws
        -> (manifest: Producer.Manifest, initializations: [Int32: Data], fragments: [Data], packetCaptionIndices: Set<Int32>) {
        let input = try NativeMediaInput.openingVOD(reader: CaptionMemoryReader(bytes), container: .matroska, matroska: catalog)
        try input.withContext { context in
            #expect(context.pointee.nb_streams == 3)
            #expect(context.pointee.streams[0]?.pointee.codecpar?.pointee.codec_id == AV_CODEC_ID_H264)
            let vtt = try #require(context.pointee.streams[1]?.pointee.codecpar?.pointee)
            #expect(vtt.codec_type == AVMEDIA_TYPE_SUBTITLE)
            #expect([AV_CODEC_ID_NONE, AV_CODEC_ID_WEBVTT].contains(vtt.codec_id))
        }
        let producer = try Producer(input: input, seekingToSourceTime: start,
            fragmentBoundaries: start > 0 ? [0, 2, 4, 6] : nil,
            endingAtSourceTime: start > 0 ? 4 : nil, initialFragmentIndex: start > 0 ? 2 : 1,
            matroskaTimedTrackCount: catalog.tracks.count, matroskaCueCatalog: catalog)
        var manifest: Producer.Manifest?, initializations: [Int32: Data] = [:], fragments: [Data] = []
        var packetCaptionIndices = Set<Int32>()
        try producer.run { event in
            switch event {
            case .manifest(let item): manifest = item
            case .initialization(let item): initializations[item.trackIndex] = item.bytes
            case .fragment(let item): fragments.append(item.bytes)
            case .subtitle(let item): packetCaptionIndices.insert(item.trackIndex)
            case .completed: break
            }
        }
        return (try #require(manifest), initializations, fragments, packetCaptionIndices)
    }

    private func serialized(_ interval: NativeSubtitleInterval) throws -> Data {
        try NativeSubtitleWebVTT.data(cues: interval.cues, intervalStartMilliseconds: interval.startMilliseconds,
            intervalEndMilliseconds: interval.endMilliseconds)
    }
}

private final class CaptionFixtureMarker: NSObject {}

private final class CaptionMemoryReader: NativeMediaByteReader, @unchecked Sendable {
    private let bytes: Data
    private var position = 0

    init(_ bytes: Data) { self.bytes = bytes }

    func read(into buffer: UnsafeMutablePointer<UInt8>, count: Int) throws -> Int {
        let amount = min(count, bytes.count - position)
        guard amount > 0 else { return 0 }
        bytes.copyBytes(to: UnsafeMutableBufferPointer(start: buffer, count: amount), from: position..<(position + amount))
        position += amount
        return amount
    }

    func seek(to offset: Int64, relativeTo origin: Int32) throws -> Int64 {
        let base: Int64
        switch origin {
        case SEEK_SET: base = 0
        case SEEK_CUR: base = Int64(position)
        case SEEK_END: base = Int64(bytes.count)
        default: throw NativeMediaHTTPRangeReader.Failure.invalidSeek
        }
        let result = base.addingReportingOverflow(offset)
        guard !result.overflow, (0...Int64(bytes.count)).contains(result.partialValue) else {
            throw NativeMediaHTTPRangeReader.Failure.invalidSeek
        }
        position = Int(result.partialValue)
        return result.partialValue
    }

    func size() throws -> Int64 { Int64(bytes.count) }
    func cancel() {}
}
