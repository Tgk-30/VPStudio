import Foundation
import Libavcodec
import Libavformat
import Libavutil
import Testing
@testable import VPStudio

@Suite("Native subtitle format fixtures", .serialized)
struct NativeEngineSubtitleFormatTests {
    // Generated with an 8 × 6 blue/white indexed rectangle, x=6 y=8,
    // 720 × 576 at 1 s. No movie or audio needed.
    private static let dvd = "ACwADiFRtVG1IVG1UbUAAAAmAxBwBPDwBQBgDQCADQYABAAJAf8ArwAmAv8="
    private static let dvb = "DxQAAQAFAALPAj8PEAABAAgeCwD/AAYACA8SAAEAGgAPAF8QgID/AV/rgIAAAl9RZsgAA18QgIAADxEAAQAQAAcACAAGSwAAAwAAAADwAA8TAAEAKQAAAQARABERELEA8BEQohAA8BEQohAA8BEQsQDwERCiEADwERCiEADwD4AAAQAA"
    private static let xsub = "WzAwOjAwOjAxLjAwMC0wMDowMDowMy4wMDBdCAAGAAYACAANAA0ABQAAAAD///8iRN0AAAAhUaVRpSFRpVGl"

    private func embedded(_ codec: AVCodecID, _ data: Data) throws -> NativeEngineSubtitleTrack {
        let format = try #require(avformat_alloc_context())
        defer { avformat_free_context(format) }
        let stream = try #require(avformat_new_stream(format, nil))
        let par = try #require(stream.pointee.codecpar)
        stream.pointee.time_base = AVRational(num: 1, den: 1_000)
        par.pointee.codec_type = AVMEDIA_TYPE_SUBTITLE
        par.pointee.codec_id = codec
        par.pointee.width = 720
        par.pointee.height = 576
        let decoder = try #require(NativeEngineSubtitleDecoder(stream: stream))
        var owned = av_packet_alloc()
        defer { av_packet_free(&owned) }
        let packet = try #require(owned)
        let result = av_new_packet(packet, Int32(data.count))
        try #require(result >= 0)
        data.copyBytes(to: packet.pointee.data, count: data.count)
        packet.pointee.pts = 1_000
        packet.pointee.duration = 2_000
        decoder.decode(packet)
        return decoder.track
    }

    @Test func embeddedTextAndTimedTextDecodeAtThePacketClock() throws {
        let cases: [(AVCodecID, String)] = [
            (AV_CODEC_ID_SUBRIP, "Hello"), (AV_CODEC_ID_WEBVTT, "Hello"),
            (AV_CODEC_ID_TEXT, "Hello"), (AV_CODEC_ID_SUBVIEWER, "Hello"),
            (AV_CODEC_ID_SAMI, "<SYNC Start=1000><P>Hello"),
            (AV_CODEC_ID_MICRODVD, "{y:i}Hello"), (AV_CODEC_ID_MPL2, "/Hello"),
            (AV_CODEC_ID_MOV_TEXT, "\0\u{5}Hello")
        ]
        for (codec, payload) in cases {
            let track = try embedded(codec, Data(payload.utf8))
            #expect(track.cues(at: 0.99).isEmpty, "codec \(codec.rawValue)")
            #expect(track.cues(at: 1.5).first?.text == "Hello", "codec \(codec.rawValue)")
            #expect(track.cues(at: 3).isEmpty, "codec \(codec.rawValue)")
        }
    }

    @MainActor @Test func scriptOverrideCanBeTurnedOffAgainWithoutLosingPlacement() throws {
        for codec in [AV_CODEC_ID_ASS, AV_CODEC_ID_SSA] {
            let source = try embedded(codec, Data(#"0,0,Default,,0,0,0,,{\an8}Hello"#.utf8))
            let track = NativeSubtitleTrack(source)
            let original = track.parts(at: 1.5, overrideStyle: false)
            let plain = track.parts(at: 1.5, overrideStyle: true)
            #expect(original.first?.textPosition?.vertical == .top)
            #expect(plain.first?.text?.string == "Hello")
            #expect(plain.first?.textPosition == nil)
            #expect(track.parts(at: 1.5, overrideStyle: false) == original)
        }
    }

    @Test func dvbDVDAndXSUBHaveVisiblePixelsAtTheirAuthoredPosition() throws {
        for (codec, encoded) in [(AV_CODEC_ID_DVB_SUBTITLE, Self.dvb), (AV_CODEC_ID_DVD_SUBTITLE, Self.dvd),
                                 (AV_CODEC_ID_XSUB, Self.xsub)] {
            let payload = try #require(Data(base64Encoded: encoded))
            let track = try embedded(codec, payload)
            #expect(track.cues(at: 0.9).isEmpty)
            let cue = try #require(track.cues(at: 1.1).first)
            #expect(cue.frame == CGRect(x: 6, y: 8, width: 8, height: 6))
            let image = try #require(cue.image)
            let pixels = try #require(image.dataProvider?.data)
            let bytes = try #require(CFDataGetBytePtr(pixels))
            #expect((0..<48).contains { bytes[$0 * 4 + 3] != 0 })
            if codec == AV_CODEC_ID_DVB_SUBTITLE { track.clear(at: 3) }
            #expect(track.cues(at: 3).isEmpty)
        }
    }

    @Test func localTimedGrammarsAndExistingFileFormats() throws {
        let cases: [(String, String)] = [
            ("movie.sub", "{1}{1}25.000\n{25}{75}{Y:i}Hello"),
            ("movie.mpl2", "[10][30]/Hello"),
            ("movie.smi", "<SAMI><SYNC Start=1000><P>Hello<SYNC Start=3000><P>&nbsp;</SAMI>"),
            ("movie.sub", "[SUBTITLE]\n00:00:01.00,00:00:03.00\nHello"),
            ("movie.sub", "[00:00:01]\nHello\n[00:00:03]\n"),
            ("movie.txt", "00:00:01:Hello\n00:00:03:"),
            ("movie.srt", "1\n00:00:01,000 --> 00:00:03,000\nHello\n"),
            ("movie.vtt", "WEBVTT\n\n00:00:01.000 --> 00:00:03.000\nHello\n"),
            ("movie.ttml", #"<tt xmlns="http://www.w3.org/ns/ttml"><body><div><p begin="1s" end="3s">Hello</p></div></body></tt>"#)
        ]
        for (name, file) in cases {
            let timeline = try sidecar(name, bytes: Data(file.utf8))
            #expect(timeline.frame(at: 1.5)?.text == "Hello", "file \(name)")
            #expect(timeline.frame(at: 3)?.text == nil, "file \(name)")
            #expect(timeline.frame(at: 0.5)?.text == nil, "file \(name)")
        }
        #expect(SubtitleFormat.parse(from: "movie.txt") == .unknown)
        #expect(SubtitleParser.parseTimedSidecar("an ordinary note").isEmpty)
        #expect(SubtitleParser.parseTimedSidecar("{0}{0}25\n{25}{75}Hello|World").first?.text == "Hello\nWorld")
    }

    private func sidecar(_ name: String, bytes: Data) throws -> SubtitleCueTimeline {
        let source = Subtitle(id: "fixture", language: "en", fileName: name, url: "",
            format: SubtitleFormat.localFormat(for: name, data: bytes))
        return try PreparedExternalSubtitle.parseBody(bytes, source: source).timeline
    }

    @Test func externalScriptOverridePreservesTheOriginalForRestoration() throws {
        for ext in ["ass", "ssa"] {
            let file = #"""
            [Script Info]
            PlayResX: 1280
            PlayResY: 720
            [Events]
            Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
            Dialogue: 0,0:00:01.00,0:00:03.00,Default,,0,0,0,,{\an8\pos(640,72)\i1}Hello
            """#
            let timeline = try sidecar("movie.\(ext)", bytes: Data(file.utf8))
            let frame = try #require(timeline.frame(at: 1.5))
            let original = try #require(frame.formatted)
            let plain = timeline.formatting(for: frame, overrideScript: true)
            #expect(!original.positioned.isEmpty)
            #expect(plain == .plain("Hello"))
            #expect(timeline.formatting(for: frame, overrideScript: false) == original)
        }
    }

    private func dvdPairPayload() throws -> Data {
        let bytes = try #require(Data(base64Encoded: Self.dvd))
        let pack: [UInt8] = [0, 0, 1, 0xba, 0x44, 0, 4, 0, 4, 1, 1, 0x89, 0xc3, 0xf8]
        func sector(_ payload: Data, first: Bool) -> Data {
            // One second on the 90 kHz clock. The continuation has no PTS.
            let header: [UInt8] = first ? [0x80, 0x80, 5, 0x21, 0, 5, 0xbf, 0x21, 0x20] : [0x80, 0, 0, 0x20]
            let length = UInt8(payload.count + header.count)
            return Data(pack + [0, 0, 1, 0xbd, 0, length] + header) + payload
        }
        return sector(bytes.prefix(18), first: true) + sector(bytes.dropFirst(18), first: false)
    }

    @Test func matchingVobSubPairUsesOnlySelectedBytesAndCanBeReloaded() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let idx = folder.appendingPathComponent("Movie.idx")
        let sub = folder.appendingPathComponent("Movie.sub")
        let unrelated = folder.appendingPathComponent("Other.sub")
        let bytes = try dvdPairPayload()
        try bytes.write(to: sub)
        try bytes.write(to: unrelated)
        let index = """
        # VobSub index file, v7
        size: 720x480
        palette: 000000, ffffff, 2244dd, ffffff, 001100, 880000, 553300, 887711, 333333, 777777, 111111, 222222, 444444, 555555, 666666, 888888
        langidx: 0
        id: en, index: 0
        timestamp: 00:00:04:000, filepos: 000000000
        path: ../unselected.sub
        """
        try Data(index.utf8).write(to: idx)
        let solo = try await ExternalSubtitleFileImportTransaction.prepareSelection([sub])
        #expect(solo.timeline.frame(at: 1.5)?.formatted?.bitmapParts.count == 1)
        let pair = try await ExternalSubtitleFileImportTransaction.prepareSelection([idx, sub], keepBody: true)
        #expect(pair.timeline.frame(at: 1.5)?.formatted == nil)
        let part = try #require(pair.timeline.frame(at: 4.5)?.formatted?.bitmapParts.first)
        #expect(part.bitmapCanvasSize == CGSize(width: 720, height: 480))
        try await MainActor.run {
            let engine = VPPlayerEngine()
            let id = try engine.addPreparedExternalSubtitle(pair, key: pair.localFileTrackKey)
            engine.selectSubtitleTrack(id)
            engine.updateSubtitleText(at: 4.5)
            #expect(engine.currentSubtitleText == nil)
            #expect(engine.currentSubtitleFormatting?.bitmapParts == [part])
            engine.updateSubtitleText(at: 7)
            #expect(engine.currentSubtitleFormatting == nil)
            engine.updateSubtitleText(at: 4.5)
            #expect(engine.currentSubtitleFormatting?.bitmapParts == [part])
            engine.selectSubtitleTrack(-1)
            #expect(engine.currentSubtitleFormatting == nil)
        }
        let stored = try #require(pair.localFileBody)
        #expect(stored.range(of: Data("unselected".utf8)) == nil)
        let restored = try await Task.detached { try PreparedExternalSubtitle.parseBody(stored, source: pair.subtitle) }.value
        #expect(restored.timeline.frame(at: 4.5)?.formatted?.bitmapParts.first?.start == 4)
        for selection in [[idx], [sub, unrelated], [idx, unrelated], [idx, sub, unrelated]] {
            await #expect(throws: ExternalSubtitlePreparationError.invalidPair) {
                _ = try await ExternalSubtitleFileImportTransaction.prepareSelection(selection)
            }
        }
    }

    @Test func dvdSidecarJoinsSplitPacksWithoutReadingAnotherFile() async throws {
        let body = try dvdPairPayload()
        let timeline = try await Task.detached { try self.sidecar("movie.sub", bytes: body) }.value
        let picture = try #require(timeline.frame(at: 1.1)?.formatted?.bitmapParts.first)
        #expect(picture.image?.width == 8)
        #expect(picture.start == 1)
        #expect(timeline.cues.isEmpty)
        #expect(timeline.frame(at: 3)?.formatted == nil)
        #expect(timeline.frame(at: 1.9)?.formatted?.bitmapParts.count == 1)
        #expect(timeline.frame(at: 0.8)?.formatted == nil)
        await #expect(throws: ExternalSubtitlePreparationError.noVisibleCues) {
            _ = try await Task.detached { try self.sidecar("movie.sub", bytes: body.dropLast()) }.value
        }
    }

    @Test func pgsAndExternalSUPShareDisplayAndClearBoundaries() async throws {
        let input = try await NativeEngineFixtures.input("PGSRec709.mkv")
        let timeline = try await Task.detached {
            try input.withContext { format -> SubtitleCueTimeline in
                let stream = try #require(format.pointee.streams[1])
                let decoder = try #require(NativeEngineSubtitleDecoder(stream: stream))
                var owned = av_packet_alloc()
                defer { av_packet_free(&owned) }
                let packet = try #require(owned)
                var sup = Data()
                var seen = 0
                while seen < 2 && av_read_frame(format, packet) >= 0 {
                    defer { av_packet_unref(packet) }
                    guard packet.pointee.stream_index == 1 else { continue }
                    decoder.decode(packet)
                    let block = Data(bytes: packet.pointee.data, count: Int(packet.pointee.size))
                    var i = 0
                    while i < block.count {
                        try #require(block.count - i >= 3)
                        let end = i + 3 + Int(block[i + 1]) * 256 + Int(block[i + 2])
                        try #require(end <= block.count)
                        sup.append(contentsOf: [0x50, 0x47])
                        var clock = UInt32(seen == 0 ? 360_000 : 990_000).bigEndian
                        withUnsafeBytes(of: &clock) { sup.append(contentsOf: $0) }
                        sup.append(contentsOf: [0, 0, 0, 0])
                        sup.append(block[i..<end])
                        i = end
                    }
                    seen += 1
                }
                #expect(decoder.track.cues(at: 4).first?.image != nil)
                #expect(decoder.track.cues(at: 11).isEmpty)
                return try self.sidecar("movie.sup", bytes: sup)
            }
        }.value
        let frame = try #require(timeline.frame(at: 5))
        #expect(frame.text == nil)
        #expect(frame.formatted?.bitmapParts.first?.image != nil)
        #expect(frame.interval == 4..<11)
        #expect(timeline.frame(at: 11)?.formatted == nil)
    }
}
