import Foundation
import CryptoKit
import Libavcodec
import Libavformat
import Libavutil
import Testing
@testable import VPStudio

@Suite("Native movie/caption cue catalog", .serialized)
struct NativeMatroskaCueCatalogTests {
    typealias Catalog = NativeMatroskaCueCatalog

    @Test(arguments: ["<font>Light 2</font>", "<s><i>Lights</i></s>"])
    func presentationDecorationsDoNotInvalidateAnEmbeddedSubRipSegment(markup: String) async throws {
        try await worker {
            let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
            let source = Bundle(for: CueBundleMarker.self).url(forResource: "NativeMediaProducer", withExtension: "mkv")
                ?? root.appendingPathComponent("Fixtures/NativeMedia/NativeMediaProducer.mkv")
            var edited = try Data(contentsOf: source)
            let range = try #require(edited.range(of: Data("Native English cue 2".utf8)))
            try #require(range.count == markup.utf8.count)
            edited.replaceSubrange(range, with: markup.utf8)
            // A same-length replacement keeps the authored block offsets and clock.
            let reader = CueMemoryReader(data: edited)
            let catalog = try Catalog.read(from: reader)
            let data = try catalog.webVTT(trackNumber: 4, sourceStart: 6_000, sourceEnd: 7_000,
                timestampShiftMicroseconds: 83_000, from: reader)
            let vtt = String(decoding: data, as: UTF8.self)
            let expected = markup.hasPrefix("<font>") ? "Light 2" : "<i>Lights</i>"
            #expect(vtt.contains("00:00:04.183 --> 00:00:07.883\n" + expected))
            #expect(!vtt.contains("<font") && !vtt.contains("<s>"))
        }
    }

    @Test func readsTheWholeMovieAndCaptionIndexWithoutDownloadingTheMovie() async throws {
        try await worker { () throws -> Void in
            let fixture = try CueFixture()
            defer { fixture.server.stop() }
            _ = try fixture.reader.seek(to: 17, relativeTo: SEEK_SET)
            let catalog = try Catalog.read(from: fixture.reader)
            #expect(try fixture.reader.seek(to: 0, relativeTo: SEEK_CUR) == 17)
            #expect(catalog.sourceLength == 127_407)
            #expect(catalog.timestampScaleNanoseconds == 1_000_000)
            #expect(catalog.durationTicks == 12_021)
            #expect(catalog.tracks.map(\.number) == [1, 2, 3, 4, 5])
            #expect(catalog.tracks.first?.defaultDurationNanoseconds == 41_666_666)
            #expect(catalog.tracks.map(\.codecID) == ["V_MPEGH/ISO/HEVC", "A_AAC", "A_AAC", "S_TEXT/UTF8", "S_TEXT/UTF8"])
            #expect(catalog.cues.filter { $0.trackNumber == 1 }.map(\.start) == (0..<12).map { Int64($0 * 1_000) })
            let captions = catalog.cues.filter { $0.trackNumber == 4 }
            #expect(captions.map(\.start) == [100, 4_100, 8_100])
            #expect(captions.map(\.duration) == [3_700, 3_700, 3_700])
            let activeAtSix = try #require(captions.first { $0.start <= 6_000 && $0.start + $0.duration! > 6_000 })
            #expect(try catalog.subtitleText(for: activeAtSix, from: fixture.reader) == "Native English cue 2")
            #expect(try fixture.reader.seek(to: 0, relativeTo: SEEK_CUR) == 17)
            let french = try #require(catalog.cues.first { $0.trackNumber == 5 && $0.start == 4_100 })
            #expect(try catalog.subtitleText(for: french, from: fixture.reader) == "Native French cue 2")
            let englishVTT = String(decoding: try catalog.webVTT(trackNumber: 4, sourceStart: 6_000, sourceEnd: 7_000,
                timestampShiftMicroseconds: 83_000, from: fixture.reader), as: UTF8.self)
            #expect(englishVTT.contains("00:00:04.183 --> 00:00:07.883\nNative English cue 2"))
            #expect(englishVTT.contains("LOCAL:00:00:06.083,MPEGTS:547470"))
            #expect(!englishVTT.contains("Native French") && !englishVTT.contains("cue 1") && !englishVTT.contains("cue 3"))
            #expect(fixture.server.responseBodyByteCount < fixture.source.count)
            #expect(fixture.server.connectionCount == 1)
            print("NATIVE_CUE_CATALOG videoKeys=12 captions=6 sourceBytes=\(fixture.server.responseBodyByteCount) totalSourceBytes=\(fixture.source.count) coldSixSecondEnglish=cue2 coldSixSecondFrench=cue2 cursorPreserved=true")
        }
    }

    @Test func readingAFutureCaptionDoesNotCorruptBufferedDemuxOrItsSourceClock() async throws {
        try await worker { () throws -> Void in
            let fixture = try CueFixture()
            defer { fixture.server.stop() }
            let catalog = try Catalog.read(from: fixture.reader)
            _ = try fixture.reader.seek(to: 0, relativeTo: SEEK_SET)
            let input = try NativeMediaInput(reader: fixture.reader)
            let expected = fixture.expected
            try input.withContext { context in
                var packet = av_packet_alloc()
                defer { av_packet_free(&packet) }
                let value = try #require(packet)
                var hashes: [Int32: SHA256] = [:], counts: [Int32: Int] = [:], ordinal = 0
                while ordinal < 2_000 {
                    if ordinal == 30 {
                        let cue = try #require(catalog.cues.first { $0.trackNumber == 4 && $0.start == 8_100 })
                        #expect(try catalog.subtitleText(for: cue, from: fixture.reader) == "Native English cue 3")
                    }
                    let result = av_read_frame(context, value)
                    if result == -541_478_725 { break }
                    try #require(result >= 0)
                    let p = value.pointee, track = p.stream_index
                    let reference = try #require(expected[String(track)])
                    let position = counts[track, default: 0]
                    #expect(p.pts == reference.presentations[position])
                    let bytes = Data(bytes: p.data!, count: Int(p.size))
                    var hash = hashes[track] ?? SHA256()
                    hash.update(data: Data(SHA256.hash(data: bytes)))
                    hashes[track] = hash
                    counts[track, default: 0] += 1
                    ordinal += 1
                    av_packet_unref(value)
                }
                #expect(ordinal == 1_422)
                for (track, hash) in hashes {
                    let actual = hash.finalize().map { String(format: "%02x", $0) }.joined()
                    #expect(actual == expected[String(track)]!.payloadSequenceSHA256)
                }
            }
        }
    }

    @Test func falseCuePositionsAndDurationsCannotYieldTheWrongCaption() async throws {
        try await worker { () throws -> Void in
            let fixture = try CueFixture()
            defer { fixture.server.stop() }
            let catalog = try Catalog.read(from: fixture.reader)
            let cue = try #require(catalog.cues.first { $0.trackNumber == 4 })
            let forged = Catalog.Cue(trackNumber: cue.trackNumber, start: cue.start, duration: cue.duration,
                                     clusterOffset: cue.clusterOffset, relativeOffset: cue.relativeOffset! + 1)
            #expect(throws: Catalog.Failure.unsupported) { try catalog.subtitleText(for: forged, from: fixture.reader) }
            let video = try #require(catalog.cues.first { $0.trackNumber == 1 })
            #expect(throws: Catalog.Failure.unsupported) { try catalog.subtitleText(for: video, from: fixture.reader) }
            #expect(throws: Catalog.Failure.unsupported) { try catalog.webVTT(trackNumber: 1, sourceStart: 0, sourceEnd: 1_000, timestampShiftMicroseconds: 83_000, from: fixture.reader) }
        }
    }

    @Test(arguments: ["match", "duplicate", "simple", "clock", "duration", "explicit", "budget"])
    func aMissingOffsetUsesOnlyOneProvenCaptionInTheNamedCluster(variant: String) async throws {
        try await worker {
            func element(_ id: [UInt8], _ payload: [UInt8]) -> [UInt8] {
                let length = payload.count
                let encoded = length < 127 ? [UInt8(length) | 0x80]
                    : [UInt8(length >> 8) | 0x40, UInt8(length & 0xff)]
                return id + encoded + payload
            }
            let french = [UInt8(0x85), 0, 100, 0] + Array("Same time, wrong language".utf8)
            let english = [UInt8(0x84), 0, 100, 0] + Array("The lighthouse stays lit.".utf8)
            let duration = element([0x9B], [0x0E, 0x74])
            let group = element([0xA0], element([0xA1], english) + duration)
            var body = element([0xE7], [0x0F, 0xA0])
                + element([0xA0], element([0xA1], french) + duration)
            if variant == "budget" { body += Array(repeating: [UInt8(0xEC), 0x80], count: 1_024).flatMap { $0 } }
            if variant == "simple" { body += element([0xA3], english) }
            body += group
            if variant == "duplicate" { body += group }
            let bytes = Data(element([0x1F, 0x43, 0xB6, 0x75], body))
            let cue = Catalog.Cue(trackNumber: 4, start: variant == "clock" ? 4_101 : 4_100,
                duration: variant == "duration" ? 3_701 : 3_700, clusterOffset: 0,
                relativeOffset: variant == "explicit" ? 0 : nil)
            let reader = CueMemoryReader(data: bytes)
            _ = try reader.seek(to: 1, relativeTo: SEEK_SET)
            let catalog = Catalog(sourceLength: Int64(bytes.count), timestampScaleNanoseconds: 1_000_000,
                durationTicks: 9_000, tracks: [.init(number: 4, type: 17, codecID: "S_TEXT/UTF8", codecPrivate: Data())],
                cues: [cue])
            switch variant {
            case "match":
                #expect(try catalog.subtitleText(for: cue, from: reader) == "The lighthouse stays lit.")
            case "explicit", "simple":
                #expect(throws: Catalog.Failure.unsupported) { try catalog.subtitleText(for: cue, from: reader) }
            case "budget":
                #expect(throws: Catalog.Failure.limitExceeded) { try catalog.subtitleText(for: cue, from: reader) }
            default:
                #expect(throws: Catalog.Failure.malformed) { try catalog.subtitleText(for: cue, from: reader) }
            }
            #expect(try reader.seek(to: 0, relativeTo: SEEK_CUR) == 1)
        }
    }

    @Test func malformedBoundariesCannotTrapOrCreateGuessedMovieMetadata() async throws {
        for prefix in [0, 1, 4, 10, 40, 100, 1_024] {
            try await worker { () throws -> Void in
                let bundle = Bundle(for: CueBundleMarker.self)
                let path = try #require(bundle.url(forResource: "NativeMediaProducer", withExtension: "mkv"))
                let source = try Data(contentsOf: path)
                let reader = CueMemoryReader(data: Data(source.prefix(prefix)))
                #expect(throws: (any Error).self) { try Catalog.read(from: reader) }
            }
        }
    }

    @Test func absentCaptionIndexIsRefusedButMissingCueDurationUsesTheActualBlock() async throws {
        try await worker { () throws -> Void in
            let bundle = Bundle(for: CueBundleMarker.self)
            let source = try Data(contentsOf: #require(bundle.url(forResource: "NativeMediaProducer", withExtension: "mkv")))
            let footer = try #require(source.range(of: Data([0x1C, 0x53, 0xBB, 0x6B]), options: .backwards)).lowerBound
            var missing = source
            for number: UInt8 in [4, 5] {
                var cursor = footer
                while let found = missing.range(of: Data([0xF7, 0x81, number]), in: cursor..<missing.count) {
                    missing[found.upperBound - 1] = 2
                    cursor = found.upperBound
                }
            }
            #expect(throws: Catalog.Failure.unsupported) { try Catalog.read(from: CueMemoryReader(data: missing)) }
            var noDuration = source
            let duration = try #require(noDuration.range(of: Data([0xB2, 0x82, 0x0E, 0x74]), in: footer..<noDuration.count))
            noDuration[duration.lowerBound] = 0xEC
            let authored = try Catalog.read(from: CueMemoryReader(data: source))
            let reader = CueMemoryReader(data: noDuration)
            _ = try reader.seek(to: 11, relativeTo: SEEK_SET)
            let repaired = try Catalog.read(from: reader)
            #expect(repaired.cues == authored.cues)
            #expect(try reader.seek(to: 0, relativeTo: SEEK_CUR) == 11)
            let cue = try #require(repaired.cues.first { $0.trackNumber == 4 })
            #expect(try repaired.subtitleText(for: cue, from: reader) == "Native English cue 1")
        }
    }

    @Test func aCueDurationThatDisagreesWithItsActualBlockIsRejected() async throws {
        try await worker { () throws -> Void in
            let bundle = Bundle(for: CueBundleMarker.self)
            var source = try Data(contentsOf: #require(bundle.url(forResource: "NativeMediaProducer", withExtension: "mkv")))
            let footer = try #require(source.range(of: Data([0x1C, 0x53, 0xBB, 0x6B]), options: .backwards)).lowerBound
            let duration = try #require(source.range(of: Data([0xB2, 0x82, 0x0E, 0x74]), in: footer..<source.count))
            source[duration.upperBound - 1] = 0x75
            let reader = CueMemoryReader(data: source)
            let catalog = try Catalog.read(from: reader)
            let cue = try #require(catalog.cues.first { $0.trackNumber == 4 })
            #expect(cue.duration == 3_701)
            #expect(throws: Catalog.Failure.malformed) { try catalog.subtitleText(for: cue, from: reader) }
        }
    }

    private func worker<T: Sendable>(_ operation: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(with: Result(catching: operation)) }
        }
    }
}

private final class CueBundleMarker: NSObject {}
private struct CueExpectedTrack: Decodable {
    let payloadSequenceSHA256: String
    let presentations: [Int64]
}
private struct CueFixture {
    let source: Data
    let expected: [String: CueExpectedTrack]
    let server: NativeMediaRangeFixtureServer
    let reader: NativeMediaHTTPRangeReader
    init() throws {
        let bundle = Bundle(for: CueBundleMarker.self)
        source = try Data(contentsOf: #require(bundle.url(forResource: "NativeMediaProducer", withExtension: "mkv")))
        expected = try JSONDecoder().decode([String: CueExpectedTrack].self, from: Data(contentsOf:
            #require(bundle.url(forResource: "NativeMediaProducerManifest", withExtension: "json"))))
        server = try NativeMediaRangeFixtureServer(media: source)
        let url = try server.start()
        reader = try NativeMediaHTTPRangeReader(stream:
            Fixtures.stream(url: url.absoluteString, fileName: "fixture.HEVC.mkv").markingTrustedConfiguredServerURL(), chunkBytes: 4_096)
    }
}

private final class CueMemoryReader: NativeMediaByteReader, @unchecked Sendable {
    private let data: Data
    private var position = 0
    init(data: Data) { self.data = data }
    func read(into buffer: UnsafeMutablePointer<UInt8>, count: Int) throws -> Int {
        let amount = min(count, data.count - position)
        guard amount > 0 else { return 0 }
        data.withUnsafeBytes { bytes in buffer.update(from: bytes.baseAddress!.assumingMemoryBound(to: UInt8.self).advanced(by: position), count: amount) }
        position += amount
        return amount
    }
    func seek(to offset: Int64, relativeTo origin: Int32) throws -> Int64 {
        let base = origin == SEEK_CUR ? position : origin == SEEK_END ? data.count : 0
        let value = Int64(base).addingReportingOverflow(offset)
        guard !value.overflow, value.partialValue >= 0, value.partialValue <= data.count else { throw NativeMediaHTTPRangeReader.Failure.invalidSeek }
        position = Int(value.partialValue)
        return Int64(position)
    }
    func size() throws -> Int64 { Int64(data.count) }
    func cancel() {}
}
