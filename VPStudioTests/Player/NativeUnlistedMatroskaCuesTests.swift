import Foundation
import Libavcodec
import Libavformat
import Libavutil
import Testing
@testable import VPStudio

@Suite("Native local Matroska seek index recovery")
struct NativeUnlistedMatroskaCuesTests {
    private static let fixtures = ["NativeMediaSeekableAVC.mkv", "NativeMediaWebMVP8Clock.webm"]
    private static let cueID = Data([0x1c, 0x53, 0xbb, 0x6b])
    private static let cueReference = Data([0x53, 0xab, 0x84, 0x1c, 0x53, 0xbb, 0x6b])
    enum SourceIndex: String, CaseIterable, Sendable { case authored, unlisted, rebuilt }

    // Expose the bytes but not the completed/pinned local-reader capability.
    private final class NonlocalReader: NativeMediaByteReader {
        let file: NativeMediaFileReader
        init(file: NativeMediaFileReader) { self.file = file }
        func size() throws -> Int64 { try file.size() }
        func seek(to offset: Int64, relativeTo origin: Int32) throws -> Int64 { try file.seek(to: offset, relativeTo: origin) }
        func read(into buffer: UnsafeMutablePointer<UInt8>, count: Int) throws -> Int { try file.read(into: buffer, count: count) }
        func cancel() { file.cancel() }
    }

    @Test(arguments: fixtures, [SourceIndex.unlisted, .rebuilt])
    func recoveredCatalogAndColdVideoMatchAuthoredFile(name: String, mode: SourceIndex) async throws {
        try await Task.detached {
            let (original, unlisted) = try Self.copies(name, mode: mode)
            defer { try? FileManager.default.removeItem(at: unlisted.deletingLastPathComponent()) }
            let file = try NativeMediaFileReader(url: unlisted)
            _ = try file.seek(to: 16, relativeTo: SEEK_SET)
            let recovered = try NativeMatroskaCueCatalog.read(from: file)
            #expect(try file.seek(to: 0, relativeTo: SEEK_CUR) == 16)
            let authored = try NativeMatroskaCueCatalog.read(from: NativeMediaFileReader(url: original))
            #expect(authored.indexOrigin == .authored && recovered.indexOrigin == (mode == .rebuilt ? .blockHeaders : .unlisted))
            #expect(recovered.durationTicks == authored.durationTicks)
            if mode == .unlisted { #expect(recovered.cues == authored.cues) }
            let nonlocal = try NonlocalReader(file: NativeMediaFileReader(url: unlisted))
            #expect(throws: NativeMatroskaCueCatalog.Failure.unsupported) {
                try NativeMatroskaCueCatalog.read(from: nonlocal)
            }

            let video = try #require(recovered.tracks.first { $0.type == 1 })
            let subtitle = try #require(recovered.tracks.first { $0.isIndexedTextSubtitle })
            let videoCues = recovered.cues.filter { $0.trackNumber == video.number }
            try #require(videoCues.count >= 3)
            #expect(videoCues.map(\.start) == authored.cues.filter { $0.trackNumber == video.number }.map(\.start))
            for cue in [videoCues[videoCues.count / 2], videoCues[videoCues.count - 1], videoCues[1]] {
                let actual = try Self.picture(unlisted, catalog: recovered, tick: cue.start)
                let expected = try Self.picture(original, catalog: authored, tick: cue.start)
                #expect(actual == expected && !actual.isEmpty)
                let clipEnd = min(Int64(recovered.durationTicks), cue.start + 1_900)
                let actualText = try recovered.webVTT(trackNumber: subtitle.number, sourceStart: cue.start,
                    sourceEnd: clipEnd, timestampShiftMicroseconds: 0, from: file)
                let expectedText = try authored.webVTT(trackNumber: subtitle.number, sourceStart: cue.start,
                    sourceEnd: clipEnd, timestampShiftMicroseconds: 0, from: NativeMediaFileReader(url: original))
                #expect(actualText == expectedText)
            }
        }.value
    }

    @Test func brokenExplicitDirectoryEntryIsNotReplacedWithGuesses() async throws {
        try await Task.detached {
            let (original, unlisted) = try Self.copies(Self.fixtures[0], mode: .unlisted)
            let directory = unlisted.deletingLastPathComponent()
            defer { try? FileManager.default.removeItem(at: directory) }
            var bytes = try Data(contentsOf: original)
            let cue = try #require(bytes.range(of: Self.cueID, options: .backwards))
            bytes[cue.upperBound - 1] = 0x6a
            let copy = directory.appending(path: "bad-seekhead.mkv")
            try bytes.write(to: copy)
            #expect(throws: NativeMatroskaCueCatalog.Failure.malformed) {
                try NativeMatroskaCueCatalog.read(from: NativeMediaFileReader(url: copy))
            }
        }.value
    }

    @Test(arguments: [SourceIndex.unlisted, .rebuilt])
    func rangeMetadataFindsOnlyARealAuthoredTable(mode: SourceIndex) async throws {
        try await Task.detached {
            let (original, copy) = try Self.copies(Self.fixtures[0], mode: mode)
            defer { try? FileManager.default.removeItem(at: copy.deletingLastPathComponent()) }
            let authored = try NativeMatroskaCueCatalog.read(from: NativeMediaFileReader(url: original))
            let bytes = try Data(contentsOf: copy)
            let server = try NativeMediaRangeFixtureServer(media: bytes, mediaPath: "/release")
            defer { server.stop() }
            let stream = StreamInfo(streamURL: try server.start(), quality: .sd, codec: .h264, audio: .unknown,
                source: .unknown, hdr: .sdr, fileName: "Release.mkv", sizeBytes: Int64(bytes.count),
                debridService: "test").markingTrustedConfiguredServerURL()
            let pin = NativeMediaHTTPRangeReader.RepresentationPin()
            let reader = try NativeMediaHTTPRangeReader(stream: stream, chunkBytes: 32 * 1_024, timeout: 5,
                representationPin: pin)
            if mode == .unlisted {
                let found = try NativeMatroskaCueCatalog.read(from: reader)
                #expect(found.indexOrigin == .unlisted && found.cues == authored.cues)
                #expect(found.durationTicks == authored.durationTicks)
                let same = try NativeMediaHTTPRangeReader(stream: stream, representationPin: pin)
                let different = try NativeMediaHTTPRangeReader(stream: stream, representationPin: .init())
                #expect(found.ownsRecoveredIndex(for: same))
                #expect(!found.ownsRecoveredIndex(for: different))
                let requestCount = server.receivedRequests.count
                #expect(throws: NativeMediaInput.Failure.unsupportedInput) {
                    try NativeMediaInput.openingVOD(reader: different, container: .matroska, matroska: found)
                }
                #expect(server.receivedRequests.count == requestCount)
            } else {
                #expect(throws: NativeMatroskaCueCatalog.Failure.unsupported) {
                    try NativeMatroskaCueCatalog.read(from: reader)
                }
            }
            #expect((1...35).contains(server.receivedRequests.count))
            #expect(server.receivedRequests.allSatisfy { $0.lowercased().contains("range: bytes=") })
        }.value
    }

    @Test func missingOpeningAccessPointOrCaptionDurationDoesNotQualifyForNativeVOD() async throws {
        try await Task.detached {
            let (_, unlisted) = try Self.copies(Self.fixtures[1], mode: .rebuilt)
            let directory = unlisted.deletingLastPathComponent()
            defer { try? FileManager.default.removeItem(at: directory) }
            let catalog = try NativeMatroskaCueCatalog.read(from: NativeMediaFileReader(url: unlisted))
            let video = try #require(catalog.tracks.first { $0.type == 1 })
            let subtitle = try #require(catalog.tracks.first { $0.type == 17 })
            let source = try Data(contentsOf: unlisted)
            for track in [video, subtitle] {
                let cue = try #require(catalog.cues.first { $0.trackNumber == track.number })
                let cluster = try Self.element(source, at: Int(cue.clusterOffset))
                let blockPosition = cluster.payload + Int(try #require(cue.relativeOffset))
                let block = try Self.element(source, at: blockPosition)
                var changed = source
                if track.type == 1 {
                    try #require(source[blockPosition] == 0xa3 && source[block.payload] == 0x81)
                    try #require(source[block.payload + 3] & 0x80 != 0)
                    changed[block.payload + 3] &= 0x7f
                } else {
                    try #require(source[blockPosition] == 0xa0)
                    var cursor = block.payload
                    while cursor < block.end, source[cursor] != 0x9b {
                        cursor = try Self.element(source, at: cursor).end
                    }
                    try #require(cursor < block.end)
                    changed[cursor] = 0xec // Void: preserve the whole BlockGroup and text bytes.
                }
                let copy = directory.appending(path: "damaged-block-\(track.number).webm")
                try changed.write(to: copy)
                #expect(throws: NativeMatroskaCueCatalog.Failure.unsupported) {
                    try NativeMatroskaCueCatalog.read(from: NativeMediaFileReader(url: copy))
                }
            }
        }.value
    }

    @Test(arguments: fixtures, SourceIndex.allCases)
    func sessionPublishesAndServesColdFragmentsAndCaptions(name: String, mode: SourceIndex) async throws {
        let (original, unlisted) = try Self.copies(name, mode: mode)
        defer { try? FileManager.default.removeItem(at: unlisted.deletingLastPathComponent()) }
        let source = mode == .authored ? original : unlisted
        var stream = Fixtures.stream(url: source.absoluteString, codec: .unknown, fileName: name)
        stream.debridService = "local"
        stream.downloadedCopyFingerprint = "unlisted-cues-test"
        #expect(await PlayerNativeBridgeRestartAdmission.confirm(stream: stream, ownsRestart: { true },
            readMode: { .apple }) == .allowed)
        let owner = try NativeMediaVODSession(stream: stream)
        defer { owner.stop() }
        let endpoint = try await owner.start(preparingSourceTime: 4.2)
        let http = URLSession(configuration: .ephemeral)
        defer { http.invalidateAndCancel() }
        func fetch(_ resource: NativeMediaLoopbackResource) async throws -> Data {
            let url = try #require(URL(string: resource.path, relativeTo: endpoint)?.absoluteURL)
            let (data, response) = try await http.data(for: URLRequest(url: url, timeoutInterval: 10))
            try #require((response as? HTTPURLResponse)?.statusCode == 200)
            return data
        }
        let master = String(decoding: try await fetch(.master), as: UTF8.self)
        #expect(master.contains("mp4a.40.2") && master.contains("TYPE=SUBTITLES"))
        let nativeVideo = try await fetch(.initialization(track: 0))
        let video = try NativeMediaHLSVideoDescription(initialization: nativeVideo)
        #expect(video.codec.hasPrefix("avc1."))
        let nativeAudio = try await fetch(.initialization(track: 1))
        let output = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_UNLISTED_CUES_OUTPUT"].map(URL.init(fileURLWithPath:))
        let stem = "\(mode.rawValue)-\(name)"
        var hasCaption = false
        for sequence in [2, 0, name.hasSuffix(".mkv") ? 11 : 3] {
            for track in [Int32(0), 1] {
                let bytes = try await fetch(.segment(track: track, sequence: sequence))
                let timing = try NativeFragmentTiming(fragment: bytes)
                #expect(timing.sequenceNumber == UInt32(sequence + 1) && timing.sampleCount > 0)
                if let output {
                    try ((track == 0 ? nativeVideo : nativeAudio) + bytes).write(
                        to: output.appending(path: "\(stem)-t\(track)-s\(sequence).mp4"))
                }
            }
            let subtitle: Int32 = name.hasSuffix(".mkv") ? 3 : 2
            let text = String(decoding: try await fetch(.subtitle(track: subtitle, sequence: sequence)), as: UTF8.self)
            #expect(text.hasPrefix("WEBVTT"))
            hasCaption = hasCaption || text.contains("-->")
            if let output { try Data(text.utf8).write(to: output.appending(path: "\(stem)-s\(sequence).vtt")) }
        }
        #expect(hasCaption)
        await owner.shutdown()
        #expect(owner.snapshot.stopped && owner.snapshot.activeJobs == 0)
    }

    private static func copies(_ name: String, mode: SourceIndex) throws -> (original: URL, unlisted: URL) {
        let original = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Fixtures/NativeMedia/" + name)
        var bytes = try Data(contentsOf: original)
        let reference = try #require(bytes.range(of: cueReference))
        // Hide only the SeekID. Cluster and authored Cues bytes/offsets stay intact.
        bytes[reference.upperBound - 1] = 0x6a
        if mode == .rebuilt {
            let cue = try #require(bytes.range(of: cueID, options: .backwards))
            let sizeOffset = cue.upperBound
            let first = bytes[sizeOffset]
            let width = try #require((1...5).first(where: { first & (1 << (8 - $0)) != 0 }))
            // Replace Cues with a valid size-preserving Void. Extend its
            // size field by three octets to keep the same payload start.
            bytes.replaceSubrange(cue.lowerBound..<(sizeOffset + width), with:
                [UInt8(0xec), UInt8(1 << (5 - width)), 0, 0, first & (0xff >> width)] + bytes[(sizeOffset + 1)..<(sizeOffset + width)])
        }
        let directory = FileManager.default.temporaryDirectory.appending(path: "unlisted-matroska-cues-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let unlisted = directory.appending(path: name)
        do { try bytes.write(to: unlisted) }
        catch { try? FileManager.default.removeItem(at: directory); throw error }
        return (original, unlisted)
    }

    private static func element(_ bytes: Data, at offset: Int) throws -> (payload: Int, end: Int) {
        func width(_ first: UInt8) throws -> Int {
            try #require((1...8).first { first & (1 << (8 - $0)) != 0 })
        }
        let sizeStart = offset + (try width(bytes[offset]))
        let sizeWidth = try width(bytes[sizeStart])
        let payload = sizeStart + sizeWidth
        let initial = Int(bytes[sizeStart] & (0xff >> sizeWidth))
        let length = bytes[(sizeStart + 1)..<payload].reduce(initial) { ($0 << 8) | Int($1) }
        return (payload, payload + length)
    }

    private static func picture(_ url: URL, catalog: NativeMatroskaCueCatalog, tick: Int64) throws -> Data {
        let input = try NativeMediaInput.openingVOD(reader: NativeMediaFileReader(url: url), container: .matroska, matroska: catalog)
        return try input.withContext { context in
            try #require(avformat_seek_file(context, 0, Int64.min, tick, tick, 0) >= 0)
            let sample = try #require(av_packet_alloc())
            var packet: UnsafeMutablePointer<AVPacket>? = sample
            defer { av_packet_free(&packet) }
            for _ in 0..<256 {
                try #require(av_read_frame(context, sample) >= 0)
                defer { av_packet_unref(sample) }
                if sample.pointee.stream_index == 0 {
                    try #require(sample.pointee.pts == tick && sample.pointee.flags & AV_PKT_FLAG_KEY != 0)
                    let bytes = try #require(sample.pointee.data)
                    return Data(bytes: bytes, count: Int(sample.pointee.size))
                }
            }
            Issue.record("No video packet after cold seek")
            return Data()
        }
    }
}
