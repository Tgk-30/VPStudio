import CoreMedia
import Foundation
import Libavcodec
import Libavformat
import Testing
@testable import VPStudio

/// Tiny synthetic disc. Both play items deliberately reset their source
/// clocks. The metadata partition and the fragmented clip use different maps.
enum DiscFixture {
    static func playlist(clips: [String], seconds: Int = 12) -> [UInt8] {
        func word(_ n: Int) -> [UInt8] { [UInt8(truncatingIfNeeded: n >> 8), UInt8(truncatingIfNeeded: n)] }
        func number(_ n: Int) -> [UInt8] { word(n >> 16) + word(n) }
        let clock = 27_063_000 // 601.4 s in the source
        var list = word(0) + word(clips.count) + word(0)
        var marks = word(clips.count)
        for (i, clip) in clips.enumerated() {
            var part = Array((clip + "M2TS").utf8) + [0, 1, 0]
            part += number(clock) + number(clock + seconds * 45_000)
            part += [UInt8](repeating: 0, count: 12)
            var streams: [UInt8] = [0, 0, 1, 1, 1] + [UInt8](repeating: 0, count: 9)
            streams += [3, 1, 0x10, 0x11, 2, 0x1b, 0x61]
            streams += [3, 1, 0x11, 0, 5, 0x81, 0x31] + Array("fra".utf8)
            streams += [3, 1, 0x12, 0, 4, 0x90] + Array("eng".utf8)
            part += word(streams.count) + streams
            list += word(part.count) + part
            marks += [0, 1] + word(i) + number(clock) + word(0xffff) + number(0)
        }
        var header = Array("MPLS0200".utf8) + number(58) + number(62 + list.count)
        header += [UInt8](repeating: 0, count: 24) + number(14) + [UInt8](repeating: 0, count: 14)
        return header + number(list.count) + list + number(marks.count) + marks
    }

    // A primary video PES header every 600 packets (> one probe page).
    // The timestamp is one millisecond times the packet index.
    static func clockedTransport() -> Data {
        let count = 42_000
        var data = Data(repeating: 0, count: count * 192)
        for i in 0..<count {
            let start = i * 192 + 4
            data[start] = 0x47
            data[start + 1] = 0x10
            data[start + 2] = 0x11
            data[start + 3] = 0x10
            guard i % 600 == 0 else { continue }
            let pts = i * 90
            let pes: [UInt8] = [0, 0, 1, 0xe0, 0, 0, 0x80, 0x80, 5, 0x21,
                UInt8(truncatingIfNeeded: pts >> 22), UInt8(truncatingIfNeeded: pts >> 14) | 1,
                UInt8(truncatingIfNeeded: pts >> 7), UInt8(truncatingIfNeeded: pts << 1) | 1]
            data[start + 1] = 0x50
            data.replaceSubrange((start + 4)..<(start + 4 + pes.count), with: pes)
        }
        return data
    }

    static func image(clip: [UInt8], playlist authored: [UInt8]? = nil, dependent: [UInt8]? = nil) -> Data {
        let block = 2_048, partition = 300, metadata = partition + 8
        var b = [UInt8](repeating: 0, count: 480 * block)
        func put(_ offset: Int, _ value: Int, _ width: Int = 4) {
            for i in 0..<width { b[offset + i] = UInt8(truncatingIfNeeded: value >> (8 * i)) }
        }
        func copy(_ offset: Int, _ bytes: [UInt8]) { b.replaceSubrange(offset..<(offset + bytes.count), with: bytes) }
        func tag(_ at: Int, _ id: Int) {
            put(at, id, 2)
            put(at + 2, 3, 2)
            let sum = b[at..<(at + 16)].reduce(UInt8(0), &+)
            b[at + 4] = sum
        }
        let anchor = 256 * block
        tag(anchor, 2)
        put(anchor + 16, 3 * block)
        put(anchor + 20, 260)
        let pd = 260 * block, lvd = pd + block
        tag(pd, 5)
        put(pd + 188, partition)
        put(pd + 192, 180)
        tag(lvd, 6)
        put(lvd + 212, block)
        put(lvd + 248, block)
        put(lvd + 256, 1, 2)
        put(lvd + 264, 70)
        put(lvd + 268, 2)
        copy(lvd + 440, [1, 6, 1, 0, 0, 0, 2, 64])
        copy(lvd + 451, Array("*UDF Metadata Partition".utf8))
        put(lvd + 486, 2)
        tag(lvd + block, 8)

        let map = (partition + 2) * block
        tag(map, 261)
        b[map + 27] = 250
        put(map + 56, block * 32)
        put(map + 172, 8)
        put(map + 176, block * 32)
        put(map + 180, 8)
        let fsd = metadata * block
        tag(fsd, 256)
        put(fsd + 400, block)
        put(fsd + 404, 1)
        put(fsd + 408, 1, 2)

        func directory(_ id: Int, _ children: [(String, Int)]) {
            let dir = (metadata + id) * block
            tag(dir, 266)
            b[dir + 27] = 4
            put(dir + 34, 3, 2) // inline contents
            var at = dir + 216
            for (name, child) in children {
                let bytes = [UInt8(8)] + Array(name.utf8)
                tag(at, 257)
                b[at + 19] = UInt8(bytes.count)
                put(at + 20, block)
                put(at + 24, child)
                put(at + 28, 1, 2)
                copy(at + 38, bytes)
                at = (at + 38 + bytes.count + 3) & ~3
            }
            put(dir + 56, at - dir - 216)
            put(dir + 212, at - dir - 216)
        }
        directory(1, [("BDMV", 2)])
        directory(2, [("index.bdmv", 3), ("PLAYLIST", 4), ("STREAM", 5)])
        directory(4, [("00001.mpls", 6)])
        if dependent != nil {
            directory(5, [("00042.m2ts", 7), ("00017.m2ts", 8)])
        } else {
            directory(5, [("00001.m2ts", 7), ("00002.m2ts", 7)])
        }
        let pl = authored ?? playlist(clips: ["00002", "00001"])
        let entry = (metadata + 6) * block
        tag(entry, 261)
        b[entry + 27] = 5
        put(entry + 34, 3, 2)
        put(entry + 56, pl.count)
        put(entry + 172, pl.count)
        copy(entry + 176, pl)

        let stream = entry + block
        tag(stream, 266)
        b[stream + 27] = 5
        put(stream + 34, 1, 2)
        put(stream + 56, clip.count)
        put(stream + 212, 32)
        put(stream + 216, block)
        put(stream + 220, 90)
        put(stream + 232, clip.count - block)
        put(stream + 236, 48)
        copy((partition + 90) * block, Array(clip.prefix(block)))
        copy((partition + 48) * block, Array(clip.dropFirst(block)))
        if let dependent {
            let second = stream + block
            tag(second, 266)
            b[second + 27] = 5
            put(second + 34, 1, 2)
            put(second + 56, dependent.count)
            put(second + 212, 16)
            put(second + 216, dependent.count)
            put(second + 220, 118)
            copy((partition + 118) * block, dependent)
        }
        return Data(b)
    }
}

@Suite("Clear disc source and base view", .serialized)
struct NativeDiscSourceTests {
    private func workspace() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        return root
    }

    private func stream(_ url: URL) -> StreamInfo {
        StreamInfo(streamURL: url, quality: .unknown, codec: .unknown, audio: .unknown,
            source: .unknown, hdr: .sdr, fileName: url.lastPathComponent, sizeBytes: nil, debridService: "local")
    }

    private func folder(_ root: URL, contents: Data) throws -> URL {
        let bdmv = root.appendingPathComponent("BDMV")
        for name in ["PLAYLIST", "STREAM"] {
            try FileManager.default.createDirectory(at: bdmv.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        let url = bdmv.appendingPathComponent("index.bdmv")
        try Data("INDX0200".utf8).write(to: url)
        try Data(DiscFixture.playlist(clips: ["00001"], seconds: 4)).write(to: bdmv.appendingPathComponent("PLAYLIST/00000.mpls"))
        try Data(DiscFixture.playlist(clips: ["00002", "00001"])).write(to: bdmv.appendingPathComponent("PLAYLIST/00001.mpls"))
        for name in ["00001.m2ts", "00002.m2ts"] { try contents.write(to: bdmv.appendingPathComponent("STREAM/" + name)) }
        return url
    }

    @Test func folderAndUDFChooseTheLongestCompleteTitleAndSeekAcrossExtents() async throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let clip = try Data(contentsOf: NativeEngineFixtures.url("NativeSeekM2TS.m2ts"))
        let index = try folder(root, contents: clip)
        let image = root.appendingPathComponent("Title.iso")
        try DiscFixture.image(clip: Array(clip)).write(to: image)
        for url in [index, image] {
            let prepared = try await NativeDiscSource.prepare(stream(url), under: url == index ? root : image)
            #expect(PlayerStreamURLPolicy.isLaunchable(prepared))
            #expect(PlaybackSessionScope.downloadsOnly.admits(prepared))
            let disc = try #require(prepared.sourceInput as? NativeDiscInput)
            #expect(disc.length == clip.count * 2)
            let timeline = try #require(disc.timeline)
            #expect(timeline.duration == 24)
            let second = timeline.position(at: 12)
            #expect(second == clip.count)
            let input: Int64 = 54_126_000
            #expect(timeline.shift(position: second, presentation: input - 1) == nil)
            #expect(timeline.shift(position: second, presentation: input) == 1_080_000 - input)
            #expect(timeline.shift(position: second, presentation: input + 1_080_000) == nil)
            let wrapped = input + (1 << 33)
            #expect(timeline.shift(position: second, presentation: wrapped) == 1_080_000 - wrapped)
            #expect(timeline.playlist.items.map(\.clip) == ["00002", "00001"])
            #expect(timeline.playlist.chapters.map(\.startTime) == [0, 12])
            #expect(timeline.playlist.languages[0x1200] == "eng")
            let reader = try disc.makeReader()
            try await Task.detached {
                var data = Data(), scratch = [UInt8](repeating: 0, count: 5_123)
                while data.count < 2 * clip.count {
                    let n = try scratch.withUnsafeMutableBufferPointer { try reader.read(into: $0.baseAddress!, count: $0.count) }
                    try #require(n > 0)
                    data += scratch.prefix(n)
                }
                #expect(data == clip + clip)
                for offset in [clip.count + 2_047, 8, clip.count - 8] {
                    _ = try reader.seek(to: Int64(offset), relativeTo: SEEK_SET)
                    let n = try scratch.withUnsafeMutableBufferPointer { try reader.read(into: $0.baseAddress!, count: 16) }
                    #expect(data[offset..<(offset + n)].elementsEqual(scratch.prefix(n)))
                }
                reader.cancel()
                #expect(throws: NativeSourceFailure.cancelled) { _ = try reader.size() }
            }.value
        }
    }

    @Test func sparseClockedClipIsTrimmedAndRetainsTheAuthoredCut() async throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("00001.m2ts")
        try await Task.detached {
            try DiscFixture.clockedTransport().write(to: file)
            var budget = 4 * 1_024 * 1_024
            let item = NativeDiscPlaylist.Item(clip: "00001", input: 810_000, output: 990_000, start: 0)
            let window = try NativeDiscFile(file).window(for: item, budget: &budget)
            #expect(window.lowerBound > 0 && window.lowerBound < 18_000 * 192)
            #expect(window.upperBound > 22_000 * 192 && window.upperBound < 42_000 * 192)
            #expect(budget > 0 && window.lowerBound % 192 == 0 && window.upperBound % 192 == 0)
        }.value
    }

    @Test func plainClipIsPreferredWhenTheDiscAlsoHasAnInterleavedView() async throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let clip = try Data(contentsOf: NativeEngineFixtures.url("NativeSeekM2TS.m2ts"))
        let index = try folder(root, contents: clip)
        let directory = root.appendingPathComponent("BDMV/STREAM/SSIF")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data().write(to: directory.appendingPathComponent("00001.ssif"))
        let prepared = try await NativeDiscSource.prepare(stream(index), under: root)
        let disc = try #require(prepared.sourceInput as? NativeDiscInput)
        #expect(disc.hasDependentView)
        #expect(disc.parts.allSatisfy { !$0.interleaved })
    }

    @Test func clearTitleJoinsPicturesAndPGSOnOneClock() async throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let clip = try Data(contentsOf: NativeEngineFixtures.url("NativeSeekM2TS.m2ts"))
        let index = try folder(root, contents: clip)
        let prepared = try await NativeDiscSource.prepare(stream(index), under: root)
        let input = try await NativeEngineSource.openTask(prepared).value
        let pipeline = NativeEnginePipeline(input: input, hardwareDecodingEnabled: false)
        defer { pipeline.stop() }
        let opened = try await Task.detached { try pipeline.open() }.value
        #expect(opened.duration == 24 && opened.chapters.map(\.startTime) == [0, 12])
        #expect(opened.audioTracks.isEmpty)
        let captions = try #require(opened.subtitles.first)
        #expect(captions.isBitmap)
        pipeline.start(at: 0)
        var stamps = [Double]()
        let limit = Date().addingTimeInterval(10)
        while Date() < limit {
            while let picture = pipeline.video.pop() {
                stamps.append(CMSampleBufferGetPresentationTimeStamp(picture).seconds)
                pipeline.consumed()
            }
            if pipeline.video.level.ended && pipeline.video.level.count == 0 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(stamps.contains { $0 >= 0 && $0 < 0.25 })
        #expect(stamps.contains { $0 >= 12 && $0 < 12.25 })
        #expect((stamps.last ?? 0) > 23)
        #expect(captions.cues(at: 5).first?.image != nil)
        #expect(captions.cues(at: 17).first?.image != nil)
    }

    @Test func audioTrackIsIdentifiedWithoutPlayingIt() async throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let clip = try Data(contentsOf: NativeEngineFixtures.url("NativeContainerM2TS.m2ts"))
        let index = try folder(root, contents: clip)
        let prepared = try await NativeDiscSource.prepare(stream(index), under: root)
        let input = try await NativeEngineSource.openTask(prepared).value
        defer { input.close() }
        let kinds = try await Task.detached {
            try input.withContext { context in
                (0..<Int(context.pointee.nb_streams)).compactMap { context.pointee.streams?[$0]?.pointee.codecpar?.pointee.codec_type.rawValue }
            }
        }.value
        #expect(kinds.contains(AVMEDIA_TYPE_AUDIO.rawValue) && kinds.contains(AVMEDIA_TYPE_SUBTITLE.rawValue))
    }

    @Test func protectionMalformedStructureAndOutOfScopeFolderAreRefused() async throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let clip = try Data(contentsOf: NativeEngineFixtures.url("NativeSeekM2TS.m2ts"))
        let index = try folder(root, contents: clip)
        let copy = stream(index)
        await #expect(throws: NativeDiscSource.Failure.unrecognized) {
            _ = try await NativeDiscSource.prepare(copy, under: index)
        }
        let marker = root.appendingPathComponent("AACS")
        try FileManager.default.createDirectory(at: marker, withIntermediateDirectories: false)
        await #expect(throws: NativeDiscSource.Failure.encrypted) {
            _ = try await NativeDiscSource.prepare(copy, under: root)
        }
        let scrambled = root.appendingPathComponent("protected.ssif")
        var bytes = clip
        bytes[7] |= 0xc0
        try bytes.write(to: scrambled)
        await #expect(throws: NativeDiscSource.Failure.encrypted) {
            _ = try await NativeDiscSource.prepare(self.stream(scrambled), under: scrambled)
        }
        let broken = root.appendingPathComponent("bad.iso")
        try Data(repeating: 0, count: 257 * 2_048).write(to: broken)
        await #expect(throws: NativeDiscSource.Failure.unrecognized) {
            _ = try await NativeDiscSource.prepare(self.stream(broken), under: broken)
        }
        #expect(throws: NativeDiscSource.Failure.unrecognized) {
            _ = try NativeDiscPlaylist(DiscFixture.playlist(clips: ["../01"]))
        }
    }

    @Test func ssifIsOnePictureAndTheExtraPIDDoesNotReachTheDecoder() async throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let clip = try Data(contentsOf: NativeEngineFixtures.url("NativeSeekM2TS.m2ts"))
        let file = root.appendingPathComponent("00001.ssif")
        var dependent = Data(clip.prefix(192))
        dependent[5] = 0x50
        dependent[6] = 0x12
        try (dependent + clip).write(to: file)
        let prepared = try await NativeDiscSource.prepare(stream(file), under: file)
        let disc = try #require(prepared.sourceInput as? NativeDiscInput)
        #expect(disc.hasDependentView)
        let prefix = try await Task.detached {
            let reader = try disc.makeReader()
            var bytes = [UInt8](repeating: 0, count: 384)
            let n = try bytes.withUnsafeMutableBufferPointer { try reader.read(into: $0.baseAddress!, count: $0.count) }
            return Array(bytes.prefix(n))
        }.value
        try #require(prefix.count == 384)
        #expect(prefix[5] == 0x1f && prefix[6] == 0xff)
        #expect(prefix.suffix(192).elementsEqual(clip.prefix(192)))
        let input = try await NativeEngineSource.openTask(prepared).value
        let pipeline = NativeEnginePipeline(input: input, hardwareDecodingEnabled: false)
        defer { pipeline.stop() }
        let opened = try await Task.detached { try pipeline.open() }.value
        #expect(pipeline.isPlayingBaseView && opened.stereo == nil)
    }

    @Test func dependentNALsAreRemovedButOrdinaryAVCAndScalableDataAreNotChanged() {
        let prefix: [UInt8] = [0, 0, 0, 1]
        let base: [UInt8] = [0x65, 0xab, 0xcd, 0x80]
        let extra: [UInt8] = [0x74, 0x01, 0x02, 0x03, 0x80]
        let scalable: [UInt8] = [0x74, 0x80, 0x02, 0x03, 0x80]
        func extract(_ bytes: [UInt8], _ length: Int) -> [UInt8]? {
            bytes.withUnsafeBufferPointer { NativeBaseView.extract($0, lengthSize: length) }
        }
        #expect(extract(prefix + base, 0) == nil)
        #expect(extract(prefix + scalable, 0) == nil)
        #expect(extract(prefix + extra, 0) == [])
        #expect(extract(prefix + base + prefix + extra, 0) == prefix + base)
        let lengthBase: [UInt8] = [0, 0, 0, 4] + base
        let lengthExtra: [UInt8] = [0, 0, 0, 5] + extra
        #expect(extract(lengthExtra + lengthBase, 4) == lengthBase)
        #expect(extract([0, 0, 0, 12] + extra, 4) == nil)
    }
}
