import Foundation
import AVFoundation
import CoreVideo
import Testing
@testable import VPStudio

@Suite("Indexed classic AVI native delivery", .serialized)
struct NativeClassicAVITests {
    @Test func defaultAVPlayerRouteKeepsTheAuthoredIndexAndSoundtrack() async throws {
        let file = fixture
        let stream = Fixtures.stream(url: file.absoluteString, codec: .xvid, fileName: "Classic.XviD.avi")
        let selector = PlayerEngineSelector()
        #expect(selector.engineOrder(for: stream, playbackMode: .apple) == [.avPlayer])
        #expect(selector.engineOrder(for: stream, playbackMode: .ksPlayerDirect) == [.ksPlayer])
        var unknown = stream
        unknown.codec = .unknown
        #expect(selector.engineOrder(for: unknown, playbackMode: .apple).isEmpty)

        let session = try NativeMediaVODSession(container: .avi, maximumVideoLookahead: 0,
            readerFactory: { _ in try NativeMediaFileReader(url: file) })
        defer { session.stop() }
        _ = try await session.start(preparingSourceTime: 1.24)
        #expect(session.snapshot.videoEncodingAttempts == 1)
        #expect(session.authoredRenditionCounts?.audio == 1 && session.authoredRenditionCounts?.text == 0)
        let master = String(decoding: try await session.resource(.master), as: UTF8.self)
        for value in ["avc1.", "mp4a.40.2", "TIME-OFFSET=1.240000", "RESOLUTION=128x96", "FRAME-RATE=25.000"] {
            #expect(master.contains(value))
        }
        for sequence in [1, 0] {
            let video = try await session.resource(.segment(track: 0, sequence: sequence))
            let timing = try NativeFragmentTiming(fragment: video)
            #expect(timing.decodeTime == Int64(sequence) * 90_000)
            #expect(timing.duration == 90_000 && timing.sampleCount == 25)
            let audio = try await session.resource(.segment(track: 1, sequence: sequence))
            #expect(try NativeFragmentTiming(fragment: audio).sampleCount > 40)
        }
        await session.shutdown()
        #expect(session.snapshot.activeJobs == 0 && session.snapshot.stopped)
    }

    @Test func corruptIndexDoesNotProduceANativeEndpoint() async throws {
        var bytes = try Data(contentsOf: fixture)
        let index = try #require(bytes.range(of: Data("idx1".utf8), options: .backwards))
        let offset = index.lowerBound + 16
        try #require(offset + 4 <= bytes.count)
        bytes[offset] ^= 1
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("invalid-avi-\(UUID()).avi")
        try bytes.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let stream = Fixtures.stream(url: file.absoluteString, codec: .xvid, fileName: "Invalid.XviD.avi")
        let session = try NativeMediaVODSession(stream: stream)
        defer { session.stop() }
        await #expect(throws: NativeAVICueCatalog.Failure.self) { _ = try await session.start() }
        #expect(session.snapshot.videoEncodingAttempts == 0 && session.transportSnapshot == nil)
        await session.shutdown()
    }

    @Test func conflictingAVIDisplayAspectStillRejectsTheNativeEndpoint() async throws {
        var bytes = try Data(contentsOf: fixture)
        let properties = try #require(bytes.range(of: Data("vprp".utf8)))
        let aspect = properties.lowerBound + 8 + 20
        try #require(aspect + 4 < bytes.count)
        // The 128x96 stream codes square pixels. Declare 16:9 display in
        // vprp, which would require 4:3 pixels for these stored dimensions.
        bytes.replaceSubrange(aspect..<aspect + 4, with: [9, 0, 16, 0])
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("invalid-aspect-\(UUID()).avi")
        try bytes.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let session = try NativeMediaVODSession(container: .avi, maximumVideoLookahead: 0) { _ in
            try NativeMediaFileReader(url: file)
        }
        defer { session.stop() }
        await #expect(throws: NativeVideoRendition.Failure.unsupported) { _ = try await session.start() }
        #expect(session.snapshot.videoEncodingAttempts == 1 && session.transportSnapshot == nil)
        await session.shutdown()
    }

    private var fixture: URL {
        let name = "NativeClassicIndexedAVI"
        return Bundle(for: FixtureMarker.self).url(forResource: name, withExtension: "avi")
            ?? TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Fixtures/NativeMedia/\(name).avi")
    }

    private final class FixtureMarker {}
}

@Suite("OpenDML indexed AVI native delivery", .serialized)
struct NativeOpenDMLAVITests {
    @Test(arguments: ["NativeClassicIndexedAVI", "NativeClassicMP3AVI-44100"])
    func multipartIndexRetainsEveryPictureAndAudioTrack(name: String) async throws {
        let source = try OpenDMLFixture(classic: Self.media(name))
        let folder = FileManager.default.temporaryDirectory
        let url = folder.appendingPathComponent("OpenDML-\(UUID()).avi")
        try source.data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let session = try NativeMediaVODSession(container: .avi, maximumVideoLookahead: 0) { _ in
            try NativeMediaFileReader(url: url)
        }
        defer { session.stop() }
        let original = try await Task.detached { try NativeAVICueCatalog.read(from: NativeMediaFileReader(url: Self.media(name))) }.value
        let multipart = try await Task.detached { try NativeAVICueCatalog.read(from: NativeMediaFileReader(url: url)) }.value
        #expect(multipart.boundaries == original.boundaries)
        #expect(multipart.tracks.map(\.samples) == original.tracks.map(\.samples))
        let endpoint = try await session.start(preparingSourceTime: source.splitTime + 0.24)
        #expect(session.authoredRenditionCounts?.audio == 1)
        let choice = try #require(try await AVURLAsset(url: endpoint).loadMediaSelectionGroup(for: .audible))
        #expect(choice.options.count == 1)
        let master = String(decoding: try await session.resource(.master), as: UTF8.self)
        #expect(master.contains("avc1.") && master.contains("mp4a.40.2"))
        let index = try #require(original.boundaries.firstIndex { abs($0 - source.splitTime) < 1e-7 })
        var picture = try await session.resource(.initialization(track: 0))
        var sound = try await session.resource(.initialization(track: 1))
        var nextAudio: Int64 = 0
        for sequence in 0..<(original.boundaries.count - 1) {
            let video = try await session.resource(.segment(track: 0, sequence: sequence))
            let videoTime = try NativeFragmentTiming(fragment: video)
            #expect(videoTime.decodeTime == Int64((original.boundaries[sequence] * 90_000).rounded()))
            let audio = try await session.resource(.segment(track: 1, sequence: sequence))
            let timing = try NativeFragmentTiming(fragment: audio)
            #expect(timing.decodeTime == nextAudio && timing.sampleCount > 0)
            nextAudio += Int64(timing.duration)
            picture.append(video)
            sound.append(audio)
        }
        #expect(index > 0)
        if let output = ProcessInfo.processInfo.environment["VPSTUDIO_OPENDML_OUTPUT"] {
            let export = URL(fileURLWithPath: output)
            try source.data.write(to: export.appendingPathComponent(name + "-OpenDML.avi"))
            try picture.write(to: export.appendingPathComponent(name + "-video.mp4"))
            try sound.write(to: export.appendingPathComponent(name + "-audio.mp4"))
        }
        await session.shutdown()
        #expect(session.snapshot.stopped && session.snapshot.activeJobs == 0)
    }

    @MainActor
    @Test(arguments: [(true, nil), (false, nil), (false, 32_768)] as [(Bool, Int?)])
    func extensionlessMultipartSourceDecodesItsSavedPictureWithoutDownloadingTheWholeFile(
        _ fixture: (vprp: Bool, responseLimit: Int?)
    ) async throws {
        let vprp = fixture.vprp
        let source = try OpenDMLFixture(classic: Self.media("NativeManagedIndexedAVI"), preservesAspectProperties: vprp)
        let origin = try NativeMediaRangeFixtureServer(media: source.data, maximumResponseBytes: fixture.responseLimit)
        defer { origin.stop() }
        let url = try origin.start()
        let stream = Fixtures.stream(url: url.absoluteString, codec: .xvid, fileName: "Resume.XviD.avi")
            .markingTrustedConfiguredServerURL()
        let selector = PlayerEngineSelector()
        #expect(url.pathExtension.isEmpty)
        #expect(selector.engineOrder(for: stream, playbackMode: .apple) == [.avPlayer])
        #expect(selector.engineOrder(for: stream, playbackMode: .ksPlayerDirect) == [.ksPlayer])
        let target = source.splitTime + 0.24
        let prepared = try await AVPlayerEngine(resolveStream: { $0 }).prepare(stream: stream,
            remuxMatroska: selector.supportsNativeBridge(for: stream), sourceTime: target)
        let preparedBytes = origin.responseBodyByteCount
        let player = try #require(prepared.avPlayer)
        player.isMuted = true
        let item = try #require(player.currentItem as? NativeMediaVODPlayerItem)
        defer { player.replaceCurrentItem(with: nil); item.nativeMediaSession.stop() }
        #expect(item.nativeMediaSession.authoredRenditionCounts?.audio == 0)
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        ])
        item.add(output)
        defer { item.remove(output) }
        try await AVPlayerEngine.waitUntilItemReady(player: player, timeout: 12)
        let seek = AVPlayerSeekRequest(player: player, to: target)
        try #require(await seek.wait(timeout: .seconds(12)) == .completed)
        var display = CMTime.invalid
        var frame: CVPixelBuffer?
        let deadline = ContinuousClock.now + .seconds(10)
        while frame == nil, ContinuousClock.now < deadline {
            frame = output.copyPixelBuffer(forItemTime: player.currentTime(), itemTimeForDisplay: &display)
            if frame == nil { try await Task.sleep(for: .milliseconds(25)) }
        }
        let pixels = try #require(frame)
        #expect(player.rate == 0 && display.seconds >= target - 0.05 && display.seconds <= target + 0.05)
        let width = CVPixelBufferGetWidth(pixels), height = CVPixelBufferGetHeight(pixels)
        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        let luma: Data
        do {
            defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
            let first = try #require(CVPixelBufferGetBaseAddressOfPlane(pixels, 0))
            let stride = CVPixelBufferGetBytesPerRowOfPlane(pixels, 0)
            var bytes = Data()
            for y in 0..<height { bytes.append(first.advanced(by: y * stride).assumingMemoryBound(to: UInt8.self), count: width) }
            luma = bytes
        }
        #expect(Set(luma).count > 20)
        let requests = origin.receivedRequests
        #expect(requests.count > 1 && requests.allSatisfy { $0.lowercased().contains("range: bytes=") })
        #expect(requests.dropFirst().allSatisfy { $0.lowercased().contains("if-range: \"native-range-fixture\"") })
        #expect(preparedBytes < source.data.count && origin.responseBodyByteCount < source.data.count)
        #expect((origin.shortenedResponseCount > 0) == (fixture.responseLimit != nil))
        print("QA_OPENDML vprp=\(vprp) cap=\(fixture.responseLimit ?? 0) shortened=\(origin.shortenedResponseCount) target=\(target) display=\(display.seconds) width=\(width) height=\(height) prepared=\(preparedBytes) decoded=\(origin.responseBodyByteCount) source=\(source.data.count)")
        if let path = ProcessInfo.processInfo.environment["VPSTUDIO_OPENDML_OUTPUT"] {
            let export = URL(fileURLWithPath: path)
            let name = fixture.responseLimit != nil ? "range-short-206" : vprp ? "range" : "range-coded-aspect"
            try source.data.write(to: export.appendingPathComponent(name + "-OpenDML.avi"))
            try luma.write(to: export.appendingPathComponent(name + "-decoded.y"))
        }
        await AVPlayerEngine.discardPreparedSession(prepared)
    }

    @Test(arguments: ["pointer", "duration", "field", "gap", "fallback"])
    func unprovedMultipartIndexesFailBeforePublishingTransport(kind: String) async throws {
        let source = try OpenDMLFixture(classic: Self.media("NativeClassicIndexedAVI"))
        var data = source.data
        let position: Int
        switch kind {
        case "pointer": position = try #require(data.range(of: Data("indx".utf8))).lowerBound + 32
        case "duration": position = try #require(data.range(of: Data("indx".utf8))).lowerBound + 44
        case "field": position = source.firstLeaf + 10
        case "gap": position = source.firstLeaf + 32
        default: position = source.legacyIndex + 12
        }
        data[position] ^= 1
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Invalid-\(UUID()).avi")
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let session = try NativeMediaVODSession(container: .avi, maximumVideoLookahead: 0) { _ in
            try NativeMediaFileReader(url: url)
        }
        defer { session.stop() }
        await #expect(throws: NativeAVICueCatalog.Failure.self) { _ = try await session.start() }
        #expect(session.snapshot.videoEncodingAttempts == 0 && session.transportSnapshot == nil)
        await session.shutdown()
    }

    private static func media(_ name: String) -> URL {
        TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/NativeMedia/\(name).avi")
    }
}

/// Repackages actual encoded fixture packets into two RIFFs. No new codec
/// packets are synthesized; the host ffprobe comparison is independent.
private struct OpenDMLFixture {
    let data: Data
    let splitTime: Double
    let firstLeaf: Int
    let legacyIndex: Int

    init(classic file: URL, preservesAspectProperties: Bool = true) throws {
        let original = try Data(contentsOf: file)
        func word(_ offset: Int) -> UInt32 {
            original.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
        }
        func tag(_ offset: Int) -> String { String(decoding: original[offset..<offset + 4], as: UTF8.self) }
        func chunks(_ range: Range<Int>) -> [(String, Range<Int>)] {
            var cursor = range.lowerBound
            var result: [(String, Range<Int>)] = []
            while cursor < range.upperBound {
                let count = Int(word(cursor + 4)), body = cursor + 8
                result.append((tag(cursor), body..<body + count))
                cursor = body + count + count % 2
            }
            return result
        }
        let root = chunks(12..<original.count)
        let hdrl = try #require(root.first { $0.0 == "LIST" && tag($0.1.lowerBound) == "hdrl" }?.1)
        let movi = try #require(root.first { $0.0 == "LIST" && tag($0.1.lowerBound) == "movi" }?.1)
        let idx1 = try #require(root.first { $0.0 == "idx1" }?.1)
        let headers = chunks(hdrl.lowerBound + 4..<hdrl.upperBound)
        let main = try #require(headers.first?.1)
        let trackLists = headers.filter { $0.0 == "LIST" && tag($0.1.lowerBound) == "strl" }
        let trackHeaders = try trackLists.map { list in
            try #require(chunks(list.1.lowerBound + 4..<list.1.upperBound).first?.1.lowerBound)
        }
        let idxRows = Array(stride(from: idx1.lowerBound, to: idx1.upperBound, by: 16))
        let offsetBase = Int(word(idx1.lowerBound + 8)) == movi.lowerBound + 4 ? 0 : movi.lowerBound
        let split = try #require(idxRows.indices.dropFirst(idxRows.count / 2).first { index in
            tag(idxRows[index]) == "00dc" && word(idxRows[index] + 4) == 0x10
        })
        let firstVideoCount = idxRows.prefix(split).filter { tag($0) == "00dc" }.count
        splitTime = Double(firstVideoCount) * Double(word(trackHeaders[0] + 20)) / Double(word(trackHeaders[0] + 24))

        func w(_ value: UInt32) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
        func q(_ value: Int) -> Data { withUnsafeBytes(of: UInt64(value).littleEndian) { Data($0) } }
        func four(_ value: String) -> Data { Data(value.utf8) }
        func chunk(_ label: String, _ value: Data) -> Data {
            four(label) + w(UInt32(value.count)) + value + Data(repeating: 0, count: value.count % 2)
        }
        let streamCount = trackHeaders.count
        func header(_ indexes: [Data]) -> Data {
            var avih = Data(original[main])
            avih.replaceSubrange(16..<20, with: w(UInt32(firstVideoCount)))
            var result = chunk("avih", avih)
            for (i, list) in trackLists.enumerated() {
                let contents = chunks(list.1.lowerBound + 4..<list.1.upperBound)
                // Optionally omit the AVI display declaration without
                // changing a single coded picture.
                let streamHeaders = preservesAspectProperties ? ["strh", "strf", "strn", "vprp"] : ["strh", "strf", "strn"]
                result += chunk("LIST", four("strl") + contents.filter { streamHeaders.contains($0.0) }
                    .reduce(into: Data()) { $0 += chunk($1.0, Data(original[$1.1])) } + chunk("indx", indexes[i]))
            }
            let video = word(trackHeaders[0] + 32)
            let mp3Frames = trackHeaders.dropFirst().reduce(UInt32(0)) { sum, h in
                sum + (word(h + 44) == 0 ? word(h + 32) : 0)
            }
            result += chunk("LIST", four("odml") + chunk("dmlh", w(video + mp3Frames) + Data(count: 244)))
            return chunk("LIST", four("hdrl") + result)
        }
        let reservedHeader = header(Array(repeating: Data(count: 56), count: streamCount))
        var referenceEntries = Array(repeating: Data(), count: streamCount)
        var encodedParts: [Data] = []
        var riffStart = 0
        var leafLocation = 0, classicLocation = 0
        for (part, rows) in [idxRows.prefix(split), idxRows.dropFirst(split)].enumerated() {
            let first = part == 0
            let base = riffStart + 12 + (first ? reservedHeader.count : 0) + 8
            var movie = four("movi"), legacy = Data()
            var leaves = Array(repeating: Data(), count: streamCount)
            var samples = Array(repeating: UInt32(0), count: streamCount)
            for row in rows {
                let offset = Int(word(row + 8)) + offsetBase, size = Int(word(row + 12))
                let stream = Int(original[row + 1]) - 48
                let packet = Data(original[offset..<offset + 8 + size + size % 2])
                let relative = UInt32(movie.count)
                let flags = word(row + 4)
                leaves[stream] += w(relative + 8) + w(UInt32(size) | (flags == 0 ? 0x8000_0000 : 0))
                samples[stream] += word(trackHeaders[stream] + 44) == 0 ? 1 : UInt32(size) / word(trackHeaders[stream] + 44)
                legacy += Data(original[row..<row + 8]) + w(relative) + w(UInt32(size))
                movie += packet
            }
            if first { leafLocation = base + movie.count }
            for i in 0..<streamCount {
                let id = "0\(i)\(i == 0 ? "dc" : "wb")"
                let leaf = chunk("ix0\(i)", Data([2, 0, 0, 1]) + w(UInt32(leaves[i].count / 8))
                    + four(id) + q(base) + w(0) + leaves[i])
                referenceEntries[i] += q(base + movie.count) + w(UInt32(leaf.count)) + w(samples[i])
                movie += leaf
            }
            var riff = four(first ? "AVI " : "AVIX") + (first ? reservedHeader : Data()) + chunk("LIST", movie)
            if first {
                classicLocation = riffStart + 8 + riff.count
                riff += chunk("idx1", legacy)
            }
            let encoded = chunk("RIFF", riff)
            encodedParts.append(encoded)
            riffStart += encoded.count
        }
        let indexes = referenceEntries.enumerated().map { i, entries in
            let id = "0\(i)\(i == 0 ? "dc" : "wb")"
            return Data([4, 0, 0, 0]) + w(2) + four(id) + Data(count: 12) + entries
        }
        encodedParts[0].replaceSubrange(12..<12 + reservedHeader.count, with: header(indexes))
        data = encodedParts[0] + encodedParts[1]
        firstLeaf = leafLocation
        legacyIndex = classicLocation
    }
}
