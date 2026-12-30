import Foundation
import AVFoundation
import CoreVideo
import Libavcodec
import Libavformat
import Libavutil
import Testing
@testable import VPStudio

@Suite("Native WebM source and authored captions", .serialized)
struct NativeWebMTests {
    @Test func vp8OwnerPublishesNativePicturesAndKeepsTheAuthoredEpisodeClock() async throws {
        let source = try Self.fixture("VP8")
        let catalog = try await Task.detached {
            try NativeMatroskaCueCatalog.read(from: NativeMediaFileReader(url: source))
        }.value
        #expect(catalog.tracks.map(\.codecID) == ["V_VP8", "A_OPUS", "D_WEBVTT/SUBTITLES"])
        #expect(catalog.cues.filter { $0.trackNumber == 1 }.map(\.start) == [0, 2000, 4000, 6000])
        let stream = Fixtures.stream(url: source.absoluteString, codec: .unknown, fileName: "Episode.VP8.webm")
        let selector = PlayerEngineSelector()
        #expect(selector.supportsNativeBridge(for: stream))
        #expect(selector.engineOrder(for: stream, playbackMode: .apple) == [.avPlayer])
        #expect(selector.engineOrder(for: stream, playbackMode: .ksPlayerDirect) == [.ksPlayer])
        let owner = try NativeMediaVODSession(stream: stream)
        defer { owner.stop() }
        _ = try await owner.start(preparingSourceTime: 4.2)
        let master = String(decoding: try await owner.resource(.master), as: UTF8.self)
        #expect(master.contains("avc1.") && master.contains("mp4a.40.2") && master.contains("TYPE=SUBTITLES"))
        #expect(!master.contains("vp08") && !master.contains("opus"))
        let initVideo = try await owner.resource(.initialization(track: 0))
        let picture = try NativeMediaHLSVideoDescription(initialization: initVideo)
        #expect(picture.width == 320 && picture.height == 180 && picture.bitDepth == 8 && picture.videoRange == nil)

        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("VP8-native-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let output = ProcessInfo.processInfo.environment["VPSTUDIO_NATIVE_VP8_OUTPUT_ROOT"].map(URL.init(fileURLWithPath:))
        for sequence in [2, 0, 3] {
            let segment = try await owner.resource(.segment(track: 0, sequence: sequence))
            let timing = try NativeFragmentTiming(fragment: segment)
            #expect(timing.sequenceNumber == UInt32(sequence + 1) && timing.sampleCount == 48)
            #expect(timing.decodeTime == Int64(sequence * 2 * 90_000))
            let text = String(decoding: try await owner.resource(.subtitle(track: 2, sequence: sequence)), as: UTF8.self)
            #expect(text.contains(sequence == 0 ? "Opening passage" : "The trail continues"))
            let file = (output ?? temporary).appendingPathComponent("vp8-video-\(sequence).mp4")
            try (initVideo + segment).write(to: file)
            try await Self.decode(file, video: true, size: (320, 180))
            let audioInit = try await owner.resource(.initialization(track: 1))
            let audio = try await owner.resource(.segment(track: 1, sequence: sequence))
            let audioFile = temporary.appendingPathComponent("audio-\(sequence).mp4")
            try (audioInit + audio).write(to: audioFile)
            try await Self.decode(audioFile, video: false)
            print("VP8_NATIVE interval=\(sequence) frames=\(timing.sampleCount) time=\(timing.decodeTime)")
        }
        await owner.shutdown()
        #expect(owner.snapshot.stopped && owner.snapshot.activeJobs == 0)
    }

    @Test func transparentVP8DoesNotPublishAnOpaqueNativeEndpoint() async throws {
        let source = try Self.fixture("VP8Alpha")
        let owner = try NativeMediaVODSession(stream:
            Fixtures.stream(url: source.absoluteString, codec: .unknown, fileName: "Layer.VP8.webm"))
        defer { owner.stop() }
        await #expect(throws: NativeMatroskaCueCatalog.Failure.unsupported) { _ = try await owner.start() }
        #expect(owner.snapshot.videoEncodingAttempts == 0)
        await owner.shutdown()
        #expect(owner.snapshot.stopped && owner.snapshot.activeJobs == 0)
    }

    @Test func blockHeadersAreNotDisplayedAsSubtitleText() throws {
        let cue = try NativeWebVTTCue(block: Data("cue-id\r\nline:80% align:start\r\n<v Narrator>Hello &amp; <b>world</b></v>".utf8))
        #expect(cue.identifier == "cue-id" && cue.settings == "line:80% align:start")
        #expect(cue.text == "<v Narrator>Hello &amp; <b>world</b></v>")
        let empty = try NativeWebVTTCue(block: Data("\n\nFrançais\nsecond line".utf8))
        #expect(empty.identifier == nil && empty.settings == nil && empty.text == "Français\nsecond line")
    }

    @Test func actualWebVTTMarkupSettingsAndInlineTimeSurviveNativePublication() throws {
        let payload = try NativeWebVTTCue(block: Data("en-two\nline:80% position:20% align:start size:60%\n<v Narrator>English <00:00:03.200>cue 2 &amp; <c.yellow>lake</c></v>".utf8))
        let cue = NativeSubtitleCue(trackIndex: 2, start: 2_483, duration: 2_400,
            timeBase: .init(numerator: 1, denominator: 1_000), text: payload.text,
            webVTT: payload, webVTTClockOffsetMilliseconds: 83)
        let text = String(decoding: try NativeSubtitleWebVTT.data(cues: [cue], intervalStartMilliseconds: 4_083,
            intervalEndMilliseconds: 6_083), as: UTF8.self)
        #expect(text.contains("en-two\n00:00:02.483 --> 00:00:04.883 line:80% position:20% align:start size:60%"))
        #expect(text.contains("<v Narrator>English <00:00:03.283>cue 2 &amp; <c.yellow>lake</c></v>"))
        #expect(!text.contains("&lt;v") && !text.contains("<00:00:03.200>"))
    }

    @Test func malformedOrInjectedCueBoundariesAreRejectedRatherThanFlattened() {
        for value in ["", "no headers", "one header\ntext", "\n\n", "id\n\ntext\n\ninjected", "id\n\ntext\0", "id\n\n00:00:00.000 --> 00:00:01.000", "NOTE\n\ntext"] {
            #expect(throws: (any Error).self) { try NativeWebVTTCue(block: Data(value.utf8)) }
        }
        #expect(throws: (any Error).self) { try NativeWebVTTCue(identifier: "id\nnew", settings: nil, text: "hello") }
        #expect(throws: (any Error).self) { try NativeWebVTTCue(identifier: nil, settings: "line:80%\nnew", text: "hello") }
        #expect(throws: (any Error).self) { try NativeWebVTTCue(block: Data(repeating: 65, count: 32_769)) }
    }

    @Test func inlineClocksCannotOverflowEscapeTheCueOrRunBackward() throws {
        for value in ["<00:00:05.000>late", "<00:00:00.100>early", "<00:00:02.000>a<00:00:01.500>b", "<999999999999999999:00:00.000>overflow"] {
            let cue = try NativeWebVTTCue(identifier: nil, settings: nil, text: value)
            #expect(throws: NativeWebVTTCue.Failure.invalidTiming) {
                try cue.authoredText(offsetMilliseconds: 83, startMilliseconds: 1_083, endMilliseconds: 5_083)
            }
        }
        let cue = try NativeWebVTTCue(identifier: nil, settings: nil, text: "<00:01.250>one<00:02.500>two")
        #expect(try cue.authoredText(offsetMilliseconds: 83, startMilliseconds: 1_083, endMilliseconds: 5_083)
            == "<00:00:01.333>one<00:00:02.583>two")
    }

    @Test func metadataSharesTheExistingCaptionByteBudget() throws {
        let payload = try NativeWebVTTCue(identifier: "id", settings: "line:80%", text: "text")
        let cue = NativeSubtitleCue(trackIndex: 2, start: 0, duration: 1,
            timeBase: .init(numerator: 1, denominator: 1), text: payload.text, webVTT: payload)
        #expect(cue.payloadByteCount == 16)
        #expect(throws: NativeWebVTTCue.Failure.limitExceeded) {
            try NativeWebVTTCue(identifier: String(repeating: "a", count: 4_096), settings: nil,
                text: String(repeating: "b", count: 30_000))
        }
    }

    @Test func extensionlessWebMUsesReleaseMetadataAndTheSelectedNativeRoute() {
        for name in ["Movie.VP9.webm", "Movie.AV1.WEBM"] {
            let stream = Fixtures.stream(url: "https://93.184.216.34/opaque-delivery", codec: .unknown, fileName: name)
            #expect(NativeMediaVODSession.canAttempt(stream))
            #expect(PlayerEngineSelector().engineOrder(for: stream, playbackMode: .apple,
                nativeBridgeSupported: NativeMediaVODSession.canAttempt(stream)) == [.avPlayer])
            #expect(PlayerEngineSelector().engineOrder(for: stream, playbackMode: .ksPlayerDirect,
                nativeBridgeSupported: true) == [.ksPlayer])
        }
    }

    @Test(arguments: ["VP9", "AV1"])
    func realCatalogRetainsBothLanguagesOverlapPositionAndColdCue(profile: String) async throws {
        let url = try Self.fixture(profile)
        try await Task.detached {
            let reader = try NativeMediaFileReader(url: url)
            defer { reader.cancel() }
            _ = try reader.seek(to: 17, relativeTo: SEEK_SET)
            let catalog = try NativeMatroskaCueCatalog.read(from: reader)
            #expect(try reader.seek(to: 0, relativeTo: SEEK_CUR) == 17)
            #expect(catalog.tracks.count == 4 && catalog.tracks[1].codecID == "A_OPUS")
            for index in [2, 3] {
                let track = catalog.tracks[index]
                #expect(track.isWebVTT && track.codecPrivate.isEmpty)
                let interval = try catalog.subtitleInterval(trackNumber: track.number, sourceStart: 4_400,
                    sourceEnd: 4_600, timestampShiftMicroseconds: 83_000, from: reader)
                #expect(interval.cues.count == 2 && interval.clockOffsetSeconds == 0.083)
                let vtt = try NativeSubtitleWebVTT.data(cues: interval.cues, intervalStartMilliseconds: interval.startMilliseconds,
                    intervalEndMilliseconds: interval.endMilliseconds)
                let text = String(decoding: vtt, as: UTF8.self)
                #expect(text.contains(index == 2 ? "en-two" : "fr-two"))
                #expect(text.contains(index == 2 ? "position:20%" : "line:75%"))
                #expect(text.contains(index == 2 ? "<00:00:03.283>" : "<00:00:03.333>"))
                #expect(text.contains("00:00:02.483 --> 00:00:04.883"))
                #expect(try reader.seek(to: 0, relativeTo: SEEK_CUR) == 17)
            }
        }.value
    }

    @Test func unknownDocumentAndWebMCodecSpoofingAreNotAccepted() async throws {
        let source = try Data(contentsOf: Self.fixture("VP9"))
        for (from, to) in [("webm", "riff"), ("V_VP9", "V_XYZ"), ("D_WEBVTT/SUBTITLES", "D_WEBVTT/METADATA_")] {
            var data = source
            let range = try #require(data.range(of: Data(from.utf8)))
            data.replaceSubrange(range, with: Data(to.utf8))
            try await Task.detached {
                let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: directory) }
                let file = directory.appendingPathComponent("spoof.webm"); try data.write(to: file)
                let reader = try NativeMediaFileReader(url: file); defer { reader.cancel() }
                #expect(throws: (any Error).self) { try NativeMatroskaCueCatalog.read(from: reader) }
            }.value
        }
    }

    @Test func alphaModeIsNotSilentlyConvertedToOpaqueVideo() async throws {
        let source = try Data(contentsOf: Self.fixture("Alpha"))
        let alpha = try #require(source.range(of: Data([0x53, 0xC0, 0x81, 0x01])))
        try await Task.detached {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("WebM-alpha-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let file = directory.appendingPathComponent("alpha.webm"); try source.write(to: file)
            let reader = try NativeMediaFileReader(url: file); defer { reader.cancel() }
            #expect(throws: NativeMatroskaCueCatalog.Failure.unsupported) { try NativeMatroskaCueCatalog.read(from: reader) }
            // Same authored index, only AlphaMode changed: this is a metadata
            // rejection control, not a claim the edited movie preserves alpha.
            var opaque = source; opaque[alpha.upperBound - 1] = 0
            let control = directory.appendingPathComponent("opaque.webm"); try opaque.write(to: control)
            let plain = try NativeMediaFileReader(url: control); defer { plain.cancel() }
            #expect(try NativeMatroskaCueCatalog.read(from: plain).tracks.first?.codecID == "V_VP9")
        }.value
    }

    @Test(arguments: ["VP9", "AV1"])
    func packetPublisherPreservesHeadersAndRestoresSpanningColdCaptions(profile: String) async throws {
        let source = try Self.fixture(profile)
        try await Task.detached {
            for time in [0.0, 4.5] {
                let input = try NativeMediaInput(reader: NativeMediaFileReader(url: source))
                let producer = try NativeMediaRemuxProducer(input: input, seekingToSourceTime: time,
                    convertedAudioTrackIndices: [1], stagedAV1VideoIndex: profile == "AV1" ? 0 : nil,
                    stagedVP9VideoIndex: profile == "VP9" ? 0 : nil)
                var cues: [NativeSubtitleCue] = []
                try producer.run { event in if case .subtitle(let cue) = event { cues.append(cue) } }
                let english = try #require(cues.first { $0.webVTT?.identifier == "en-two" })
                let french = try #require(cues.first { $0.webVTT?.identifier == "fr-two" })
                #expect(english.webVTT?.settings?.contains("position:20%") == true)
                #expect(french.text.contains("Narratrice") && french.text.contains("<00:00:03.250>"))
                #expect(cues.filter { $0.webVTT?.identifier == "en-two" }.count == 1)
                #expect(cues.filter { $0.webVTT?.identifier == "fr-two" }.count == 1)
                #expect(producer.status == .completed)
            }
        }.value
    }

    @Test(arguments: ["VP9", "AV1"])
    func nativeOwnerPublishesConvertedVideoAudioAndEveryCaption(profile: String) async throws {
        let source = try Self.fixture(profile)
        let owner = try NativeMediaVODSession(maximumVideoLookahead: 0, memoryHeadroom: { true }, readerFactory: { _ in
            try NativeMediaFileReader(url: source)
        })
        do {
            _ = try await owner.start(preparingSourceTime: 4.5)
            let master = String(decoding: try await owner.resource(.master), as: UTF8.self)
            #expect(master.contains("avc1.") && master.contains("mp4a.40.2"))
            #expect(!master.contains("vp09") && !master.contains("av01") && master.contains("SUBTITLES="))
            for index in [2, 3] {
                let data = try await owner.resource(.subtitle(track: Int32(index), sequence: 2))
                let text = String(decoding: data, as: UTF8.self)
                #expect(text.contains(index == 2 ? "en-two" : "fr-two"))
                #expect(text.contains(index == 2 ? "position:20%" : "line:75%"))
                #expect(text.contains("<v ") && text.contains("<i>"))
            }
            for sequence in [2, 0, 1] {
                let directory = FileManager.default.temporaryDirectory.appendingPathComponent("WebM-native-" + UUID().uuidString)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: directory) }
                for index in [0, 1] {
                    let initialization = try await owner.resource(.initialization(track: Int32(index)))
                    let segment = try await owner.resource(.segment(track: Int32(index), sequence: sequence))
                    let file = directory.appendingPathComponent("track-\(index).mp4")
                    try (initialization + segment).write(to: file)
                    try await Self.decode(file, video: index == 0)
                }
            }
            await owner.shutdown()
            #expect(owner.snapshot.stopped && owner.snapshot.activeJobs == 0)
        } catch { await owner.shutdown(); throw error }
    }

    static func fixture(_ profile: String) throws -> URL {
        let name = "NativeMediaWebM\(profile)Clock"
        if let root = ProcessInfo.processInfo.environment["VPSTUDIO_NATIVE_WEBM_FIXTURE_ROOT"] {
            return URL(fileURLWithPath: root).appendingPathComponent(name + ".webm")
        }
        return try #require(Bundle(for: WebMFixtureMarker.self).url(forResource: name, withExtension: "webm"))
    }

    private static func decode(_ file: URL, video: Bool, size: (Int, Int) = (1_280, 720)) async throws {
        let asset = AVURLAsset(url: file)
        let track = try #require(try await asset.loadTracks(withMediaType: video ? .video : .audio).first)
        try await Task.detached {
            let reader = try AVAssetReader(asset: asset)
            let settings: [String: Any] = video
                ? [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
                : [AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMIsFloatKey: true, AVLinearPCMBitDepthKey: 32]
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
            reader.add(output); try #require(reader.startReading())
            defer { reader.cancelReading() }
            var count = 0, previous: Double?
            while let sample = output.copyNextSampleBuffer() {
                let time = CMSampleBufferGetPresentationTimeStamp(sample).seconds
                #expect(time.isFinite && (previous.map { time > $0 } ?? true)); previous = time
                count += video ? 1 : CMSampleBufferGetNumSamples(sample)
                if video {
                    let image = try #require(CMSampleBufferGetImageBuffer(sample))
                    #expect(CVPixelBufferGetWidth(image) == size.0 && CVPixelBufferGetHeight(image) == size.1)
                }
                try #require(count < 100_000)
            }
            #expect(reader.status == .completed)
            #expect(video ? count == 48 : count > 90_000)
        }.value
    }
}

private final class WebMFixtureMarker: NSObject {}
