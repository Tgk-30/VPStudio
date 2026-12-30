import AVFoundation
import Foundation
import Testing
@testable import VPStudio

@Suite("Indexed AVI with MP3", .serialized)
struct NativeClassicAVIMP3Tests {
    @MainActor
    @Test func remoteAVIReadsTheRIFFHeaderInOnePinnedPageBeforeDemux() async throws {
        let bytes = try Data(contentsOf: fixture(48_000))
        let origin = try NativeMediaRangeFixtureServer(media: bytes)
        defer { origin.stop() }
        let stream = Fixtures.stream(url: try origin.start().absoluteString, codec: .xvid,
                                     fileName: "Classic.XviD.avi").markingTrustedConfiguredServerURL()
        let session = try NativeMediaVODSession(stream: stream)
        defer { session.stop() }

        _ = try await session.start(preparingSourceTime: 2.24)
        let requests = origin.receivedRequests.map { $0.lowercased() }
        let ranges = requests.compactMap { request in
            request.components(separatedBy: "\r\n").first { $0.hasPrefix("range: bytes=") }
        }
        #expect(ranges.count == requests.count)
        #expect(ranges.first == "range: bytes=0-32767")
        // The main header lies in the opening block. It is reused when the
        // demuxer starts rather than issuing tiny RIFF-field requests again.
        let openingBlockRequests = ranges.filter { range in
            let start = range.dropFirst("range: bytes=".count).prefix { $0 != "-" }
            return Int(start).map { $0 < 32_768 } == true
        }
        #expect(openingBlockRequests == ["range: bytes=0-32767"])
        #expect(requests.dropFirst().allSatisfy { $0.contains("if-range: \"native-range-fixture\"") })
        let video = try await session.resource(.segment(track: 0, sequence: 2))
        let audio = try await session.resource(.segment(track: 1, sequence: 2))
        #expect(try NativeFragmentTiming(fragment: video).decodeTime == 187_500)
        #expect(try NativeFragmentTiming(fragment: audio).sampleCount > 0)
        await session.shutdown()
        #expect(session.snapshot.stopped && session.snapshot.activeJobs == 0)
    }

    @Test(arguments: [44_100, 48_000])
    func nativeResumeKeepsTheIndexedPictureHoldAndMP3Soundtrack(rate: Int) async throws {
        let source = fixture(rate)
        let session = try NativeMediaVODSession(container: .avi, maximumVideoLookahead: 0) { _ in
            try NativeMediaFileReader(url: source)
        }
        defer { session.stop() }
        let endpoint = try await session.start(preparingSourceTime: 2.24)
        #expect(session.snapshot.videoEncodingAttempts == 1)
        #expect(session.authoredRenditionCounts?.audio == 1)
        let master = String(decoding: try await session.resource(.master), as: UTF8.self)
        #expect(master.contains("avc1.") && master.contains("mp4a.40.2") && master.contains("TIME-OFFSET=2.240000"))
        let asset = AVURLAsset(url: endpoint)
        let audio = try #require(try await asset.loadMediaSelectionGroup(for: .audible))
        #expect(audio.options.count == 1)
        let audioPlaylist = String(decoding: try await session.resource(.playlist(track: 1)), as: UTF8.self)
        #expect(audioPlaylist.contains(rate == 44_100 ? "#EXTINF:0.939524," : "#EXTINF:0.924667,"))

        // The ordinary muxed AVI has one zero-byte slot after picture 0.
        // That slot holds the first picture; it is not a missing decode.
        let starts = [0, 97_500, 187_500, 277_500, 367_500]
        var pictures: [Int: Data] = [:], sound: [Int: Data] = [:]
        for i in [2, 0, 3, 1] {
            let video = try await session.resource(.segment(track: 0, sequence: i))
            let timing = try NativeFragmentTiming(fragment: video)
            #expect(timing.decodeTime == Int64(starts[i]))
            #expect(timing.duration == Int64(starts[i + 1] - starts[i]) && timing.sampleCount == 12)
            pictures[i] = video
            sound[i] = try await session.resource(.segment(track: 1, sequence: i))
        }
        var video = try await session.resource(.initialization(track: 0))
        var audioBytes = try await session.resource(.initialization(track: 1))
        var nextSample: Int64 = 0
        for i in 0..<4 {
            video.append(try #require(pictures[i]))
            let bytes = try #require(sound[i])
            let timing = try NativeFragmentTiming(fragment: bytes)
            #expect(timing.decodeTime == nextSample)
            nextSample = timing.decodeTime + Int64(timing.duration)
            audioBytes.append(bytes)
        }
        #expect((192_000...197_000).contains(nextSample))
        if let output = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_PROGRESSIVE_OUTPUT"] {
            let folder = URL(fileURLWithPath: output)
            try video.write(to: folder.appendingPathComponent("MP3-AVI-\(rate)-video.mp4"))
            try audioBytes.write(to: folder.appendingPathComponent("MP3-AVI-\(rate)-audio.mp4"))
        }
        await session.shutdown()
        #expect(session.snapshot.stopped && session.snapshot.activeJobs == 0)
    }

    @Test func readAheadUsesTheInterleavedAVIIndexSpan() async throws {
        let url = fixture(48_000)
        let actual = try await Task.detached {
            let input = try NativeMediaFileReader(url: url)
            defer { input.cancel() }
            return try NativeAVICueCatalog.read(from: input)
        }.value
        let raw = try Data(contentsOf: url)
        let movi = try #require(raw.range(of: Data("movi".utf8)))
        let index = try #require(raw.range(of: Data("idx1".utf8), options: .backwards))
        func field(_ offset: Int) -> Int {
            raw[offset..<offset + 4].withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self))) }
        }
        let points = stride(from: index.upperBound + 4, to: raw.count - 15, by: 16).compactMap { row in
            raw[row..<row + 4].elementsEqual(Data("00dc".utf8)) && field(row + 4) == 0x10
                ? movi.lowerBound + field(row + 8) : nil
        } + [index.lowerBound]
        #expect(points.count == actual.boundaries.count)
        for sequence in 0..<(points.count - 1) {
            #expect(actual.intervalReadAheadBytes(sequence: sequence)
                == min(1_024 * 1_024, max(32 * 1_024, points[sequence + 1] - points[sequence])))
        }
        #expect(actual.intervalReadAheadBytes(sequence: -1) == nil)
        #expect(actual.intervalReadAheadBytes(sequence: points.count - 1) == nil)
    }

    @MainActor
    @Test func defaultModeCreatesAnActualAVPlayerItemWithTheAVITrack() async throws {
        let source = fixture(48_000)
        let stream = Fixtures.stream(url: source.absoluteString, codec: .xvid, fileName: "Classic.XviD.avi")
        let selector = PlayerEngineSelector()
        #expect(selector.engineOrder(for: stream, playbackMode: .apple) == [.avPlayer])
        #expect(selector.engineOrder(for: stream, playbackMode: .ksPlayerDirect) == [.ksPlayer])
        let prepared = try await AVPlayerEngine(resolveStream: { $0 }).prepare(stream: stream,
            remuxMatroska: selector.supportsNativeBridge(for: stream), sourceTime: 2.24)
        let player = try #require(prepared.avPlayer)
        let item = try #require(player.currentItem as? NativeMediaVODPlayerItem)
        player.isMuted = true
        defer { player.replaceCurrentItem(with: nil); item.nativeMediaSession.stop() }
        let audio = try #require(try await item.asset.loadMediaSelectionGroup(for: .audible))
        #expect(prepared.engineKind == .avPlayer && player.rate == 0)
        #expect(audio.options.count == 1 && item.nativeMediaSession.authoredRenditionCounts?.audio == 1)
        await AVPlayerEngine.discardPreparedSession(prepared)
        #expect(item.nativeMediaSession.snapshot.stopped)
    }

    @Test(arguments: [false, true])
    func falseHoldOrMultiFrameAudioBlockFailsBeforePublication(falsifiesHold: Bool) async throws {
        var bytes = try Data(contentsOf: fixture(48_000))
        if falsifiesHold {
            let movie = try #require(bytes.range(of: Data("movi".utf8)))
            let index = try #require(bytes.range(of: Data("idx1".utf8), options: .backwards))
            let rows = stride(from: index.lowerBound + 8, to: bytes.count - 15, by: 16)
            let empty = try #require(rows.first { row in
                bytes[row..<row + 4].elementsEqual(Data("00dc".utf8))
                    && bytes[row + 12..<row + 16].allSatisfy { $0 == 0 }
            })
            let relative = bytes[empty + 8..<empty + 12].withUnsafeBytes {
                Int(UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self)))
            }
            let size = movie.lowerBound + relative + 4
            try #require(bytes[size] == 0)
            bytes[size] = 1 // idx1 still claims that no picture exists here.
        } else {
            let wave = try #require(bytes.range(of: Data([0x55, 0, 2, 0, 0x80, 0xbb, 0, 0])))
            try #require(bytes[wave.lowerBound + 26] == 1)
            bytes[wave.lowerBound + 26] = 2
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("malformed-\(UUID()).avi")
        try bytes.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let session = try NativeMediaVODSession(container: .avi) { _ in try NativeMediaFileReader(url: url) }
        defer { session.stop() }
        await #expect(throws: NativeAVICueCatalog.Failure.self) { _ = try await session.start() }
        #expect(session.transportSnapshot == nil && session.snapshot.videoEncodingAttempts == 0)
    }

    private func fixture(_ rate: Int) -> URL {
        let name = "NativeClassicMP3AVI-\(rate)"
        return Bundle(for: FixtureMarker.self).url(forResource: name, withExtension: "avi")
            ?? TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Fixtures/NativeMedia/\(name).avi")
    }

    private final class FixtureMarker {}
}
