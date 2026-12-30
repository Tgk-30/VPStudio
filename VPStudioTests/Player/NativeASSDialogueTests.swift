import AVFoundation
import Foundation
import Testing
@testable import VPStudio

@Suite("Native ASS dialogue", .serialized)
struct NativeASSDialogueTests {
    @Test func wrapModeControlsSoftBreaksWithoutChangingHardBreaks() throws {
        let header = NativeASSDialogue.Header(codecPrivate: Data("[Script Info]\nWrapStyle: 2".utf8))
        let input = #"0,0,Default,,0,0,0,,First\nSecond{\q0} stays\njoined{\q}Again\nNew line\NHard line"#
        let cue = try NativeASSDialogue.cue(packet: input, header: header)
        #expect(cue?.text == "First\nSecond stays joinedAgain\nNew line\nHard line")
        let next = try NativeASSDialogue.cue(packet: #"1,0,Default,,0,0,0,,Reset\nNext event"#, header: header)
        #expect(next?.text == "Reset\nNext event")
        let noHeaderOverride = try NativeASSDialogue.cue(packet: #"0,0,Default,,0,0,0,,{\q2}Top\nBottom"#)
        #expect(noHeaderOverride?.text == "Top\nBottom")
    }

    @Test func escapedBracesRemainLiteralWithoutActivatingOverrideTags() throws {
        let cue = try NativeASSDialogue.cue(packet: #"0,0,Default,,0,0,0,,Read \{gate\} & <map>. Brace: \{"#)
        #expect(cue?.text == "Read {gate} &amp; &lt;map&gt;. Brace: {")
        let drawing = try NativeASSDialogue.cue(packet: #"0,0,Default,,0,0,0,,{\p1}m 0 0 \{ignore{\p0}Visible \}"#)
        #expect(drawing?.text == "Visible }")
    }

    @Test func emphasisPreservesPunctuationLinesAndUnicodeWithoutLeakingOverrides() throws {
        let input = #"1,0,Default,,0,0,0,,{\pos(20,30)\i1}Stop, look & <go>{\i0}\N日本語\hnext\nword"#
        let parsed = try NativeASSDialogue.cue(packet: input)
        let cue = try #require(parsed)
        #expect(cue.text == "<i>Stop, look &amp; &lt;go&gt;</i>\n日本語\u{00a0}next word")
        #expect(cue.settings == nil)
    }

    @Test func styleDefaultsNamedResetsAndInlineTogglesStayBalancedAcrossLines() throws {
        let header = NativeASSDialogue.Header(codecPrivate: Data("""
            [V4+ Styles]
            Format: Italic, Name, Alignment, Underline, Bold
            Style: -1,Default,2,0,-1
            Style: 0,Signs,8,-1,0
            """.utf8))
        let cue = try NativeASSDialogue.cue(packet: #"0,0,Default,,0,0,0,,Both{\b0} italic\N{\rSigns}sign{\u0} plain{\r} both"#, header: header)
        #expect(cue?.text == "<b><i>Both</i></b><i> italic</i>\n<u>sign</u> plain<b><i> both</i></b>")
        #expect(cue?.settings == nil)
        let sign = try NativeASSDialogue.cue(packet: #"0,0,Signs,,0,0,0,,Sign\N\h\NLine 2"#, header: header)
        #expect(sign?.text == "<u>Sign</u>\n<u>Line 2</u>")
        #expect(sign?.settings == "line:5%,start position:50%,center align:center")
    }

    @Test func staticPositionUsesBothCanvasAxesAndFirstRecognizedAlignment() throws {
        let header = NativeASSDialogue.Header(codecPrivate: Data("""
            [Script Info]
            PlayResX: 800
            PlayResY: 600
            """.utf8))
        let cue = try NativeASSDialogue.cue(packet: #"0,0,D,,0,0,0,,{\an9\pos(648,90)\an1}Right-side sign"#, header: header)
        #expect(cue?.text == "Right-side sign")
        #expect(cue?.settings == "line:15%,start position:81%,line-right align:right")
        for override in [#"\pos(nan,20)"#, #"\pos(-1,20)"#, #"\pos(900,20)"#, #"\pos(100,200)\move(100,200,600,100)"#] {
            let fallback = try NativeASSDialogue.cue(packet: "0,0,D,,0,0,0,,{\(override)}Dialogue", header: header)
            #expect(fallback?.settings == nil && fallback?.text == "Dialogue")
        }
    }

    @Test func legacySSAStylesAndTransformsDoNotInventLiveEffects() throws {
        let legacy = NativeASSDialogue.Header(codecPrivate: Data("""
            [V4 Styles]
            Format: Name, Italic, Alignment, Bold
            Style: Legacy,-1,6,0
            """.utf8))
        let cue = try NativeASSDialogue.cue(packet: #"0,Marked=0,*Legacy,,0,0,0,,{\t(0,200,\b1\p1)\bord4\iclip(1,2,3,4)}SSA title"#, header: legacy)
        #expect(cue?.text == "<i>SSA title</i>")
        #expect(cue?.settings == "line:5%,start position:50%,center align:center")
        let aligned = try NativeASSDialogue.cue(packet: #"0,0,D,,0,0,0,,{\a11\b700\u1}Right"#)
        #expect(aligned?.text == "<b><u>Right</u></b>")
        #expect(aligned?.settings == "line:50%,center position:95%,line-right align:right")
        let weighted = try NativeASSDialogue.cue(packet: #"0,0,D,,0,0,0,,{\b800}Heavy{\b300}Light"#)
        #expect(weighted?.text == "<b>Heavy</b>Light")
    }

    @Test func invalidOptionalStyleMetadataRetainsDialogueWithoutInjectingSettings() throws {
        for text in [
            "[V4+ Styles]\nFormat: Name, Bold, Bold\nStyle: Default,1,1",
            "[V4+ Styles]\nFormat: Name, Bold\nStyle: Default,1\nStyle: Default,0",
            String(repeating: "x", count: 128 * 1_024 + 1),
        ] {
            let header = NativeASSDialogue.Header(codecPrivate: Data(text.utf8))
            let cue = try NativeASSDialogue.cue(packet: #"0,0,Default,,0,0,0,,{\pos(150,30)}Literal <i> text"#, header: header)
            #expect(cue?.text == "Literal &lt;i&gt; text")
            #expect(cue?.settings == nil)
        }
    }

    @Test func emphasisThatExceedsTheCueBudgetFallsBackToOriginalDialogue() throws {
        let text = #"0,0,Default,,0,0,0,,{\b1\i1\u1}"# + String(repeating: #"Word\N"#, count: 1_500)
        let cue = try NativeASSDialogue.cue(packet: text)
        #expect(cue?.text == Array(repeating: "Word", count: 1_500).joined(separator: "\n"))
    }

    @Test func drawingOnlyIsNotAReadableCueAndMixedEventsKeepDialogue() throws {
        #expect(try NativeASSDialogue.cue(packet: #"0,1,Default,,0,0,0,,{\p1}m 0 0 l 100 0{\p0}"#) == nil)
        let cue = try NativeASSDialogue.cue(packet: #"0,1,Default,,0,0,0,,{\p1}m 0 0{\p0}{\pbo10\t(0,30,\p4)}Real\N\Ndialogue"#)
        #expect(cue?.text == "Real\ndialogue")
        #expect(try NativeASSDialogue.cue(packet: #"0,,Default,,0,0,0,,SSA style plain text"#)?.text == "SSA style plain text")
    }

    @Test func malformedCueCannotEscapeOrInventTiming() throws {
        for packet in ["0,0,missing fields", "NaN,0,D,,0,0,0,,hi", "0,0,D,,0,0,0,,hi\0",
                       #"0,0,D,,0,0,0,,{\p1 lost group"#, #"0,0,D,,0,0,0,,{\p-1}invalid drawing"#] {
            #expect(throws: NativeASSDialogue.Failure.malformed) { _ = try NativeASSDialogue.cue(packet: packet) }
        }
        let overLimit = "0,0,D,,0,0,0,," + String(repeating: "x", count: 32_768)
        #expect(throws: NativeASSDialogue.Failure.limitExceeded) { _ = try NativeASSDialogue.cue(packet: overLimit) }
        let cue = try NativeASSDialogue.cue(packet: #"0,0,D,,0,0,0,,00:00:00.000 --> 00:00:10.000\N\N<STYLE>"#)
        #expect(cue?.text == "00:00:00.000 --&gt; 00:00:10.000\n&lt;STYLE&gt;")
    }

    @Test func decodedVTTEntitiesAreLiteralAndNeverReinterpretedAsMarkup() {
        let cues = SubtitleParser.parseVTT("WEBVTT\n\n00:00:00.000 --> 00:00:01.000\n<b>First</b> &amp; &lt;go&gt; &amp;lt;\n")
        #expect(cues.first?.text == "First & <go> &lt;")
    }

    @Test func nativeOwnerPublishesDialogueAtColdResumeAndEarlierIntervals() async throws {
        let source = try fixture("NativeMediaASSDialogueClock")
        let owner = try NativeMediaVODSession(maximumVideoLookahead: 0, memoryHeadroom: { true },
            readerFactory: { _ in try NativeMediaFileReader(url: source) })
        defer { owner.stop() }
        _ = try await owner.start(preparingSourceTime: 4.2)
        let master = String(decoding: try await owner.resource(.master), as: UTF8.self)
        #expect(master.contains("avc1.") && master.contains("mp4a.40.2") && master.contains("wvtt"))
        #expect(master.contains("English Dialogue (3, adapted ASS)") && master.contains("French Control (4)"))
        #expect(owner.authoredCaptionTrack(names: ["English Dialogue (3, adapted ASS)"], language: nil) == 2)
        let video = try await owner.resource(.segment(track: 0, sequence: 2))
        let initializer = try await owner.resource(.initialization(track: 0))
        try await readFrames(initializer + video)
        let audio = try await owner.resource(.segment(track: 1, sequence: 2))
        #expect(!audio.isEmpty && owner.snapshot.videoEncodingAttempts == 0)

        let resumed = String(decoding: try await owner.resource(.subtitle(track: 2, sequence: 2)), as: UTF8.self)
        #expect(resumed.contains("Crosses the seek boundary, stays visible.") && resumed.contains("After the sign."))
        #expect(!resumed.contains("m 0 0") && !resumed.contains("Default,"))
        #expect(owner.captionPresentation(track: 2, at: 4.2)?.text == "Crosses the seek boundary, stays visible.")
        #expect(owner.captionPresentation(track: 2, at: 4.55)?.text == nil)

        let first = String(decoding: try await owner.resource(.subtitle(track: 2, sequence: 0)), as: UTF8.self)
        #expect(first.contains("<i>First, cue &amp; &lt;mark&gt;</i>\nSecond line."))
        #expect(first.contains("line:77.78%,end position:50%,center align:center"))
        #expect(!first.contains("pos(") && !first.contains("Crosses the seek boundary"))
        #expect(owner.captionPresentation(track: 2, at: 1.0)?.text == "First, cue & <mark>\nSecond line.")
        let sign = owner.captionPresentation(track: 2, at: 1.0)?.content?.positioned.first
        #expect(sign?.runs.first == .init(text: "First, cue & <mark>", emphasis: .italic))
        #expect(sign?.placement.x == 0.5)

        _ = try await owner.resource(.subtitle(track: 2, sequence: 1))
        #expect(owner.captionPresentation(track: 2, at: 2.25)?.text == nil)
        #expect(owner.captionPresentation(track: 2, at: 3.5)?.text == "Crosses the seek boundary, stays visible.")
        _ = try await owner.resource(.subtitle(track: 3, sequence: 2))
        #expect(owner.captionPresentation(track: 3, at: 4.2)?.text == "Le repère reste visible.")

        await owner.shutdown()
        #expect(owner.snapshot.activeJobs == 0 && owner.snapshot.stopped)
    }

    @Test func indexedAndSequentialReadersPublishTheSameStyledCue() async throws {
        let source = try fixture("NativeMediaASSDialogueClock")
        try await Task.detached {
            let reader = try NativeMediaFileReader(url: source)
            let catalog = try NativeMatroskaCueCatalog.read(from: reader)
            let assTrack = catalog.tracks.first(where: \.isASS)
            let track = try #require(assTrack)
            let indexed = try catalog.subtitleInterval(trackNumber: track.number, sourceStart: 0, sourceEnd: 2_000,
                                                       timestampShiftMicroseconds: 0, from: reader)
            let expected = try #require(indexed.cues.first?.webVTT)
            #expect(expected.settings == "line:77.78%,end position:50%,center align:center")
            let producer = try NativeMediaRemuxProducer(input: NativeMediaInput(reader: NativeMediaFileReader(url: source)))
            var matching = 0
            try producer.run { event in
                if case .subtitle(let cue) = event, cue.webVTT == expected { matching += 1 }
            }
            #expect(matching == 1)
        }.value
    }

    @Test func directDemuxRestoresTheSpanningCueOnceWithAnIndependentSeek() async throws {
        let source = try fixture("NativeMediaASSDialogueClock")
        try await Task.detached {
            let producer = try NativeMediaRemuxProducer(input: NativeMediaInput(reader: NativeMediaFileReader(url: source)),
                                                        seekingToSourceTime: 4.2)
            var spanCount = 0, laterCount = 0
            try producer.run { event in
                if case .subtitle(let cue) = event, cue.trackIndex == 2 {
                    if cue.text == "Crosses the seek boundary, stays visible." { spanCount += 1 }
                    if cue.text == "After the sign." { laterCount += 1 }
                }
            }
            #expect(spanCount == 1 && laterCount == 1)
        }.value
    }

    @Test func unrelatedAttachmentDoesNotReachNativePublication() async throws {
        let source = try fixture("NativeMediaASSOtherAttachment")
        let owner = try NativeMediaVODSession(maximumVideoLookahead: 0,
            readerFactory: { _ in try NativeMediaFileReader(url: source) })
        defer { owner.stop() }
        await #expect(throws: NativeMediaRemuxProducer.Failure.unsupportedTracks) {
            _ = try await owner.start(preparingSourceTime: 4.2)
        }
        await owner.shutdown()
        #expect(owner.snapshot.activeJobs == 0)
    }

    private func fixture(_ name: String) throws -> URL {
        try #require(Bundle(for: ASSDialogueFixtureBundle.self).url(forResource: name, withExtension: "mkv"))
    }

    private func readFrames(_ media: Data) async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("ass-dialogue-\(UUID()).mp4")
        defer { try? FileManager.default.removeItem(at: file) }
        try media.write(to: file)
        let asset = AVURLAsset(url: file)
        let reader = try AVAssetReader(asset: asset)
        let video = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let output = AVAssetReaderTrackOutput(track: video, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        ])
        reader.add(output)
        try #require(reader.startReading())
        var frameCount = 0
        while let sample = output.copyNextSampleBuffer() {
            let picture = try #require(CMSampleBufferGetImageBuffer(sample))
            #expect(CVPixelBufferGetWidth(picture) == 320 && CVPixelBufferGetHeight(picture) == 180)
            frameCount += 1
        }
        #expect(frameCount == 48 && reader.status == .completed)
    }
}

private final class ASSDialogueFixtureBundle {}
