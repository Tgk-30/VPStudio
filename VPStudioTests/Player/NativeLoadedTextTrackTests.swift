import AVFoundation
import CoreMedia
import Foundation
import Testing
@testable import VPStudio

@Suite("Native loaded text track")
struct NativeLoadedTextTrackTests {
    typealias Track = NativeLoadedTextTrack
    typealias Cue = SubtitleParser.SubtitleCue

    @Test @MainActor func episodeOffsetsNeverDisplayDialogueInTheAdjacentEpisodes() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("Fixture.S02E04.fr.srt")
        try """
            1
            00:00:00,500 --> 00:00:01,250
            <i>Early line.</i>

            2
            00:00:59,000 --> 00:01:00,250
            Late line.
            """.write(to: file, atomically: true, encoding: .utf8)
        let coordinate = try #require(EpisodePlaybackCoordinate(season: 2, episode: 4))
        let scope = PlayerChapterBrowserScope.episode(id: "fixture-s02e04", coordinate: coordinate, interval: 95.25..<155.5)
        let clock = try #require(LocalSubtitleEpisodeClock(scope: scope))
        let unscoped = try PreparedExternalSubtitle.loadLocalFile(file)
        let imported = try unscoped.usingLocalFileTiming(.episode, episodeClock: clock)
        var subtitle = imported.subtitle
        subtitle.url = file.absoluteString
        let catalogClock = try #require(CatalogEpisodeSubtitleClock(coordinate: coordinate, fileName: "Fixture.S02E03-E05.mkv",
            chapters: [.init(id: 1, title: "S02E03", startTime: 0, endTime: 95.25),
                       .init(id: 2, title: "S02E04", startTime: 95.25, endTime: 155.5),
                       .init(id: 3, title: "S02E05", startTime: 155.5, endTime: 183)], duration: 183))
        let catalog = try await PreparedExternalSubtitle.loadCatalogAsync(subtitle, episodeClock: catalogClock)
        #expect(catalog.catalogEpisodeClock == catalogClock)

        for prepared in [imported, catalog] {
            let engine = VPPlayerEngine()
            let originalID = try engine.addPreparedExternalSubtitle(prepared, key: nil)
            engine.selectSubtitleTrack(originalID)
            let selection = try #require(engine.externalSubtitleTimingSelection)
            #expect(engine.setExternalSubtitleTiming(1_000, for: selection))
            engine.updateSubtitleText(at: 94.8)
            #expect(engine.currentSubtitleText == nil)
            engine.updateSubtitleText(at: 95.25)
            #expect(engine.currentSubtitleText == "Early line.")
            #expect(engine.currentSubtitleFormatting?.dialogue.first?.emphasis == .italic)
            engine.updateSubtitleText(at: 95.5)
            #expect(engine.currentSubtitleText == nil)

            #expect(engine.setExternalSubtitleTiming(-500, for: selection))
            engine.updateSubtitleText(at: 155.499)
            #expect(engine.currentSubtitleText == "Late line.")
            engine.updateSubtitleText(at: 155.5)
            #expect(engine.currentSubtitleText == nil)

            let source = try #require(engine.subtitleTranslationSource)
            let translatedCues = source.cues.map {
                Cue(id: $0.id, startTime: $0.startTime, endTime: $0.endTime, text: "Übersetzung")
            }
            let translated = try engine.installSubtitleTranslation(translatedCues, from: source, language: .german)
            engine.selectSubtitleTrack(translated)
            engine.updateSubtitleText(at: 155.499)
            #expect(engine.currentSubtitleText == "Übersetzung")
            engine.updateSubtitleText(at: 155.5)
            #expect(engine.currentSubtitleText == nil)
            #if !VPSTUDIO_EPISODE_SUBTITLE_EDGE_BASELINE
            let snapshot = try #require(engine.nativeLoadedSubtitleSnapshot)
            #expect(snapshot.preferredID == translated && snapshot.sources.count == 2)
            #expect(snapshot.sources.allSatisfy { $0.mediaInterval == clock.interval })
            let selected = try #require(snapshot.sources.first)
            let rendered = try Track(cues: selected.cues, duration: 183, offset: selected.offset,
                                     styles: selected.styles, mediaInterval: selected.mediaInterval)
            #expect(rendered.samples.last(where: { !$0.text.isEmpty })?.end == 9_330_000)
            #expect(engine.ownsNativeLoadedSubtitleSnapshot(snapshot))
            let edited = try #require(engine.externalSubtitleTimingSelection)
            #expect(engine.setExternalSubtitleTiming(0, for: edited))
            #expect(!engine.ownsNativeLoadedSubtitleSnapshot(snapshot))
            #endif
            #expect(!engine.isPlaying && engine.currentTime == 0)
        }
    }

    #if !VPSTUDIO_EPISODE_SUBTITLE_EDGE_BASELINE
    @Test func entirelyClippedEpisodeCanWriteALegibleSubtitleOnlyTrack() async throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let track = try Track(cues: [Cue(id: 1, startTime: 1, endTime: 1.25, text: "Dialogue")],
            duration: 3, offset: 2, mediaInterval: 1..<2)
        #expect(track.samples == [sample(0, 3, "")])
        _ = try await checkNativeOutput(track, in: scratch)
    }
    #endif

    @Test func episodeLimitedNativeSamplesAndWebVTTRoundInwardAndClear() throws {
        let interval = 0.5004..<1.6006
        let early = Cue(id: 1, startTime: 0.5504, endTime: 1.0504, text: "Episode greeting")
        let late = Cue(id: 2, startTime: 1.3006, endTime: 1.6006, text: "Episode farewell")
        func authored(_ cue: Cue, offset: TimeInterval) throws -> Track {
            #if VPSTUDIO_EPISODE_SUBTITLE_EDGE_BASELINE
            try Track(cues: [cue], duration: 2, offset: offset)
            #else
            try Track(cues: [cue], duration: 2, offset: offset, mediaInterval: interval)
            #endif
        }
        let before = try #require(try authored(early, offset: 0.2).samples.first { !$0.text.isEmpty })
        let after = try #require(try authored(late, offset: -0.2).samples.first { !$0.text.isEmpty })
        #expect(before.start == 30_024)
        #expect(after.end == 96_036)
        func text(_ cue: Cue, offset: TimeInterval) throws -> String {
            #if VPSTUDIO_EPISODE_SUBTITLE_EDGE_BASELINE
            let source = NativeLoadedSubtitleHLS.Source(id: 41, name: "Loaded", language: "fr", offset: offset, cues: [cue])
            #else
            let source = NativeLoadedSubtitleHLS.Source(id: 41, name: "Loaded", language: "fr", offset: offset,
                cues: [cue], mediaInterval: interval)
            #endif
            let layout = try NativeLoadedSubtitleHLS(plan: subtitleOnlyFixturePlan(), sources: [source], requiredID: 41, sourceTime: 0)
            let choice = try #require(layout.choices.first)
            #expect(choice.id == source.id)
            let response = try layout.response(.subtitle(track: choice.track, sequence: 0))
            return String(decoding: try #require(response), as: UTF8.self)
        }
        #expect(try text(early, offset: 0.2).contains("00:00:00.501 --> 00:00:00.850"))
        #expect(try text(late, offset: -0.2).contains("00:00:01.501 --> 00:00:01.600"))
        #if !VPSTUDIO_EPISODE_SUBTITLE_EDGE_BASELINE
        let blank = try authored(early, offset: 2)
        #expect(blank.samples == [sample(0, 2, "")])
        let blankWebVTT = try text(early, offset: 2)
        #expect(blankWebVTT.hasPrefix("WEBVTT") && !blankWebVTT.contains(" --> "))
        #endif
    }

    private func subtitleOnlyFixturePlan() throws -> NativeMediaVODPlan {
        func integer(_ value: UInt32) -> Data { Data((0..<4).map { UInt8((value >> ((3 - $0) * 8)) & 255) }) }
        func box(_ type: String, _ payload: Data) -> Data { integer(UInt32(payload.count + 8)) + Data(type.utf8) + payload }
        let config = Data([1, 100, 0, 10, 255, 225, 0])
        var visual = Data(repeating: 0, count: 78)
        visual[24] = 5; visual[26] = 2; visual[27] = 208
        var moov = box("stsd", integer(0) + integer(1) + box("avc1", visual + box("avcC", config)))
        for type in ["stbl", "minf", "mdia", "trak", "moov"] { moov = box(type, moov) }
        let catalog = NativeMatroskaCueCatalog(sourceLength: 128, timestampScaleNanoseconds: 1_000_000, durationTicks: 2_000,
            tracks: [.init(number: 1, type: 1, codecID: "V_MPEG4/ISO/AVC", codecPrivate: config)],
            cues: [.init(trackNumber: 1, start: 0, duration: nil, clusterOffset: 64, relativeOffset: nil)])
        let track = NativeMediaRemuxProducer.Track(index: 0, codec: .h264, timeBase: .init(numerator: 1, denominator: 1_000),
            language: nil, title: nil, isDefault: true, isForced: false)
        let manifest = NativeMediaRemuxProducer.Manifest(sessionID: UUID(), tracks: [track], sourceDuration: 2,
            requestedSourceTime: 0, decodeAnchorSourceTime: 0, timestampShiftMicroseconds: 0, trackOffsets: [0: 0], trackDecodeStarts: [0: 0])
        return try NativeMediaVODPlan(catalog: catalog, manifest: manifest,
            initializations: [0: box("ftyp", Data("isom".utf8)) + moov], frameDuration: 1 / 24.0)
    }

    @Test func loadedClockMovesByInverseOffsetWithHalfOpenOverlapAndExplicitClear() throws {
        let cues = [
            Cue(id: 2, startTime: 2.5, endTime: 4, text: "Deuxième"),
            Cue(id: 1, startTime: 1.5, endTime: 3.5, text: "First"),
            Cue(id: 3, startTime: 8, endTime: 12, text: "Clipped")
        ]
        let track = try Track(cues: cues, duration: 9, offset: 1.5)
        #expect(track.samples == [
            sample(0, 1, "First"),
            sample(1, 2, "Deuxième\nFirst"),
            sample(2, 2.5, "Deuxième"),
            sample(2.5, 6.5, ""),
            sample(6.5, 9, "Clipped")
        ])
        let delayed = try Track(cues: [cues[1]], duration: 9, offset: -1.25)
        #expect(delayed.samples == [sample(0, 2.75, ""), sample(2.75, 4.75, "First"), sample(4.75, 9, "")])
    }

    @Test func invalidOrEntirelyOutOfRangeInputDoesNotCreateAnEmptyNativeTrack() throws {
        let cue = Cue(id: 0, startTime: 1, endTime: 2, text: "Example")
        #expect(throws: Track.Failure.invalidClock) { try Track(cues: [cue], duration: .infinity, offset: 0) }
        #expect(throws: Track.Failure.invalidClock) { try Track(cues: [cue], duration: 9, offset: .nan) }
        #expect(throws: Track.Failure.empty) { try Track(cues: [cue], duration: 0.5, offset: 0) }
        #expect(throws: Track.Failure.tooLarge) {
            try Track(cues: Array(repeating: cue, count: SubtitleParser.maximumCueCount + 1), duration: 9, offset: 0)
        }
    }

    @Test func remoteAndUnqualifiedSourcesAreNotReopenedOrRewritten() async throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let cue = Cue(id: 0, startTime: 1, endTime: 2, text: "Example")
        let remote = AVURLAsset(url: try #require(URL(string: "https://example.invalid/stream.mp4")))
        let localHLS = AVURLAsset(url: scratch.appendingPathComponent("index.m3u8"))
        for source in [remote, localHLS] {
            await #expect(throws: NativeLoadedSubtitleComposition.Failure.unsupportedSource) {
                try await NativeLoadedSubtitleComposition.prepare(source: source, cues: [cue], offset: 0.1,
                                                                   language: "en", scratch: scratch)
            }
        }
        #expect(!FileManager.default.fileExists(atPath: scratch.path))
    }

    @Test func nativeWriterCreatesARealLegibleAssetFromSRTAndOnlyOwnsItsTemporaryFile() async throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let original = scratch.appendingPathComponent("original.srt")
        let source = "1\n00:00:01,250 --> 00:00:02,750\nCafé & tea<BR />Coming up.\n\n"
            + "2\n00:00:03,200 --> 00:00:06,400\nLater\n"
        try Data(source.utf8).write(to: original)
        let prepared = try PreparedExternalSubtitle.loadLocalFile(original)
        let track = try Track(cues: prepared.timeline.cues, duration: 8, offset: 0.05)
        #expect(track.samples.first { !$0.text.isEmpty } == sample(1.2, 2.7, "Café & tea\nComing up."))
        let fileURL = try await checkNativeOutput(track, in: scratch)
        #expect(!FileManager.default.fileExists(atPath: fileURL.path))
        #expect(try String(contentsOf: original, encoding: .utf8) == source)
    }

    @Test func fractionalMovieEndUsesTheAuthoredClockInTheWrittenSidecar() async throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let duration = 60.208
        let track = try Track(cues: [.init(id: 1, startTime: 0.1, endTime: 80, text: "External signal")],
                              duration: duration, offset: 0)
        let file = try await track.write(in: scratch, languageTag: "en")
        defer { withExtendedLifetime(file) {} }
        let sidecar = AVURLAsset(url: file.url)
        let written = try #require(try await sidecar.loadTracks(withMediaType: .subtitle).first)
        let expected = CMTime(value: track.duration, timescale: Track.timescale)
        #expect(try await sidecar.load(.duration) == expected)
        #expect(try await written.load(.timeRange).end == expected)
        _ = try await checkNativeOutput(track, in: scratch)
    }

    @Test func nativeWriterPreservesPortableEmphasisAcrossAdjacentCues() async throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let source = scratch.appendingPathComponent("voice.en.vtt")
        try """
            WEBVTT

            00:01.250 --> 00:02.250
            📻 <b>Café</b> now

            00:02.250 --> 00:03.250
            📻 <i>Café</i> now

            00:02.750 --> 00:03.250
            <u>駆けろ</u>
            """.write(to: source, atomically: true, encoding: .utf8)
        let prepared = try PreparedExternalSubtitle.loadLocalFile(source)
        let track = try Track(cues: prepared.timeline.cues, duration: 4, offset: 0.25,
                              styles: prepared.timeline.styles)
        _ = try await checkNativeOutput(track, in: scratch, emphasis: [
            60_000: [style(2, 6, 1)], 120_000: [style(2, 6, 2)],
            150_000: [style(2, 6, 2), style(11, 14, 4)]
        ])
    }

    @Test func nativeWriterKeepsVietnameseCombiningMarksAndTheOriginalCueClock() async throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let source = scratch.appendingPathComponent("scene.vi.srt")
        // CP1258 "Tiếng Việt" encoded outside the decoder under test.
        let authored = try #require(Data(base64Encoded: "VGnq7G5nIFZp6vJ0"))
        let bytes = Data("1\n00:00:01,250 --> 00:00:02,750\n<i>".utf8) + authored + Data("</i>\n".utf8)
        try bytes.write(to: source)
        let prepared = try PreparedExternalSubtitle.loadLocalFile(source)
        let track = try Track(cues: prepared.timeline.cues, duration: 4, offset: 0.25,
                              styles: prepared.timeline.styles)
        let first = try #require(track.samples.first { !$0.text.isEmpty })
        #expect(prepared.subtitle.language == "vi")
        #expect(first.start == 60_000 && first.end == 150_000)
        #expect(first.text == "Tiếng Việt")
        #expect(first.dialogue == [.init(text: "Tiếng Việt", emphasis: .italic)])
        _ = try await checkNativeOutput(track, in: scratch,
            emphasis: [60_000: [style(0, first.text.unicodeScalars.count, 2)]], language: "vi")
        #expect(try Data(contentsOf: source) == bytes)
    }

    private func style(_ start: Int, _ end: Int, _ flags: UInt8) -> NativeTX3GSample.Style {
        .init(start: start, end: end, fontID: 1, flags: flags, fontSize: 16, color: .max)
    }

    private func checkNativeOutput(_ source: Track, in scratch: URL,
                                   emphasis: [Int64: [NativeTX3GSample.Style]] = [:],
                                   language: String = "en") async throws -> URL {
        let file = try await source.write(in: scratch, languageTag: language)
        defer { withExtendedLifetime(file) {} }
        let asset = AVURLAsset(url: file.url)
        let inventory = try await asset.load(.tracks)
        #expect(inventory.map(\.mediaType) == [.subtitle])
        let track = try #require(inventory.first)
        let format = try #require(try await track.load(.formatDescriptions).first)
        #expect(CMFormatDescriptionGetMediaSubType(format) == kCMTextFormatType_3GText)
        let group = try #require(try await asset.loadMediaSelectionGroup(for: .legible))
        #expect(group.options.contains { $0.extendedLanguageTag == language })
        #expect(try await asset.load(.duration) == CMTime(value: source.duration, timescale: Track.timescale))
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        try #require(reader.canAdd(output))
        reader.add(output)
        try #require(reader.startReading())
        var samples: [Track.Sample] = []
        while let buffer = output.copyNextSampleBuffer() {
            // AVAssetReader emits zero-sample edit boundaries in addition to
            // packets. A genuine clear is still a timed, two-byte tx3g sample.
            if CMSampleBufferGetNumSamples(buffer) == 0 {
                #expect(CMSampleBufferGetDuration(buffer) == .zero)
                #expect(CMSampleBufferGetDataBuffer(buffer) == nil)
                continue
            }
            try #require(CMSampleBufferGetNumSamples(buffer) == 1)
            let block = try #require(CMSampleBufferGetDataBuffer(buffer))
            let size = CMBlockBufferGetDataLength(block)
            var bytes = [UInt8](repeating: 0, count: size)
            try #require(CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: size, destination: &bytes) == noErr)
            try #require(bytes.count >= 2)
            let length = Int(bytes[0]) * 256 + Int(bytes[1])
            try #require(length <= bytes.count - 2)
            let text = try #require(String(bytes: bytes.dropFirst(2).prefix(length), encoding: .utf8))
            let pts = CMSampleBufferGetPresentationTimeStamp(buffer)
            let end = pts + CMSampleBufferGetDuration(buffer)
            let entry = sample(pts.seconds, end.seconds, text)
            let written = try NativeTX3GSample(data: Data(bytes))
            #expect(written.modifiers.isEmpty)
            #expect(written.styles == (emphasis[entry.start] ?? []))
            samples.append(entry)
        }
        #expect(reader.status == .completed)
        #expect(samples == source.samples.map { sample in
            Track.Sample(start: sample.start, end: sample.end, text: sample.text)
        })
        return file.url
    }

    private func sample(_ start: Double, _ end: Double, _ text: String) -> Track.Sample {
        let scale = Double(Track.timescale)
        return .init(start: Int64((start * scale).rounded()), end: Int64((end * scale).rounded()), text: text)
    }
}
