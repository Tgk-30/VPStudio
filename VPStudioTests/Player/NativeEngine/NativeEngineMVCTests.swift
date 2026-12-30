import CoreMedia
import CoreVideo
import Foundation
import Libavcodec
import Libavformat
import Libavutil
import Testing
@testable import VPStudio

/// Original, silent AVC Stereo High bitstream. Each 32×16 picture is two
/// I_PCM macroblocks. Distinct constant colours and a deliberately reordered
/// POC make a duplicated eye or attaching the current packet's PTS visible.
private enum MVCFixture {
    static let sps: [UInt8] = [0x67,0x64,0,0x29,0xac,0xec,0xba,1,0xb4,0x11,8,0xa2,0x40]
    static let subset: [UInt8] = [0x6f,0x80,0,0x29,0x4b,0x3b,0x2e,0x80,0x6d,4,0x42,0x28,0x95,0x5f,0x29,0x85,0x48,0x80]
    static let pps: [UInt8] = [0x68,0xce,0x38,0x80]
    static let otherPPS: [UInt8] = [0x68,0x48,0xe3,0x88]
    static let order = [0, 2, 1]

    static func picture(_ index: Int, other: Bool) -> [[UInt8]] {
        let baseHeaders: [[UInt8]] = [[0x65,0xb8,0x40,0x86,0x80], [0x61,0xb8,0xa2,0x1a], [0x61,0xb9,0x12,0x1a]]
        let otherHeaders: [[UInt8]] = [[0x74,0,0,0x45,0xb4,0x10,0x21,0xa0],
            [0x74,0x40,0,0x41,0xb4,0x28,0x86,0x80], [0x74,0x40,0,0x41,0xb4,0x44,0x86,0x80]]
        var slice = other ? otherHeaders[index] : baseHeaders[index]
        for block in 0...1 {
            if block == 1 { slice += [0x0d, 0] }
            let y = UInt8(31 + order[index] * 20 + (other ? 32 : 0) + block)
            slice += [UInt8](repeating: y, count: 256)
            slice += [UInt8](repeating: other ? 96 : 95, count: 64)
            slice += [UInt8](repeating: other ? 164 : 165, count: 64)
        }
        slice.append(0x80)
        if other { return (index == 0 ? [subset, otherPPS] : []) + [slice] }
        let prefix: [UInt8] = index == 0 ? [0x6e,0,0,5] : [0x6e,0x40,0,1]
        return (index == 0 ? [sps, pps] : []) + [prefix, slice]
    }

    static func word(_ n: Int) -> [UInt8] { [UInt8(truncatingIfNeeded: n >> 8), UInt8(truncatingIfNeeded: n)] }
    static func number(_ n: Int) -> [UInt8] { word(n >> 16) + word(n) }
    static func encode(_ nals: [[UInt8]], annexB: Bool) -> [UInt8] {
        nals.flatMap { (annexB ? [0,0,0,1] : number($0.count)) + $0 }
    }

    static func playlist(right: Bool) -> [UInt8] {
        var item = Array("00042M2TS".utf8) + [0, 1, 0]
        item += number(45_000) + number(90_000) + [UInt8](repeating: 0, count: 12)
        let list = word(0) + word(1) + word(0) + word(item.count) + item
        var sub = Array("00017M2TS".utf8) + [0, 0, 0, 0]
        sub += number(90_000) + number(135_000) + word(0) + number(45_000)
        let path: [UInt8] = [0, 8, 0, 0, 0, 1] + word(sub.count) + sub
        let contents = word(1) + number(path.count) + path
        let ext = number(contents.count) + contents
        var entry = number(24) + [0,0,0,1] + word(2) + word(2)
        entry += number(24) + number(ext.count) + ext
        var header = Array("MPLS0200".utf8) + number(58) + number(0) + number(62 + list.count)
        header += [UInt8](repeating: 0, count: 20) + number(14) + [UInt8](repeating: 0, count: 14)
        if right { header[56] = 0x10 }
        return header + number(list.count) + list + number(entry.count) + entry
    }

    /// Minimal Matroska with no audio, clusters in decode order and
    /// non-monotonic SimpleBlock times. Use the same coded pictures as above.
    static func matroska(split: Bool, missing: Bool) -> Data {
        func item(_ tag: [UInt8], _ payload: [UInt8]) -> [UInt8] {
            let size = payload.count < 127 ? [UInt8(0x80 + payload.count)] : word(0x4000 + payload.count)
            return tag + size + payload
        }
        let header = item([0x42,0x82], Array("matroska".utf8)) + item([0x42,0x87], [4]) + item([0x42,0x85], [2])
        var file = item([0x1a,0x45,0xdf,0xa3], header)
        let info = item([0x2a,0xd7,0xb1], [0x0f,0x42,0x40]) + item([0x4d,0x80], [65]) + item([0x57,0x41], [65])
        var segment = item([0x15,0x49,0xa9,0x66], info)
        var tracks = [UInt8]()
        for id in 1...(split ? 2 : 1) {
            var track = item([0xd7], [UInt8(id)]) + item([0x73,0xc5], [UInt8(id)]) + item([0x83], [1])
            track += item([0x88], [id == 1 ? 1 : 0]) + item([0x86], Array("V_MPEG4/ISO/AVC".utf8))
            let config: [UInt8] = [1,0x64,0,0x29,0xff,0xe1] + word(sps.count) + sps + [1] + word(pps.count) + pps
            track += item([0x63,0xa2], config) + item([0x23,0xe3,0x83], number(40_000_000))
            track += item([0xe0], item([0xb0], [32]) + item([0xba], [16]))
            tracks += item([0xae], track)
        }
        segment += item([0x16,0x54,0xae,0x6b], tracks)
        var cluster = item([0xe7], [0])
        for i in order.indices {
            let clock = word(order[i] * 40) + [i == 0 ? 0x80 : 0]
            let right = missing && i == 1 ? [] : picture(i, other: true)
            let left = picture(i, other: false) + (split ? [] : right)
            cluster += item([0xa3], [0x81] + clock + encode(left, annexB: false))
            if split && !right.isEmpty {
                cluster += item([0xa3], [0x82] + clock + encode(right, annexB: false))
            }
        }
        segment += item([0x1f,0x43,0xb6,0x75], cluster)
        file += item([0x18,0x53,0x80,0x67], segment)
        return Data(file)
    }

    private static func table(_ id: UInt8, _ section: [UInt8]) -> [UInt8] {
        var crc = UInt32.max
        for byte in section {
            crc ^= UInt32(byte) << 24
            for _ in 0..<8 { crc = (crc << 1) ^ (crc >> 31 == 0 ? 0 : 0x04c11db7) }
        }
        var bytes: [UInt8] = [0,0,0,0,0x47,0x40,id,0x10,0] + section + number(Int(crc))
        bytes += [UInt8](repeating: 0xff, count: 192 - bytes.count)
        return bytes
    }

    private static func clock(_ value: Int, type: UInt8) -> [UInt8] {
        [type | 1] + word((value >> 15) << 1 | 1) + word(value << 1 | 1)
    }

    /// Primary AVC PID 0x1011, extension PID 0x1012; only the primary
    /// declares a programme. Deliberately put the two clips on different
    /// clocks when a playlist ties them together.
    static func transport(other: Bool = true, start: Int = 180_000) -> [UInt8] {
        var result = [UInt8](), counter: UInt8 = 0
        if !other {
            result += table(0, [0,0xb0,13,0,1,0xc1,0,0,0,1,0xe0,0x64])
            result += table(0x64, [2,0xb0,18,0,1,0xc1,0,0,0xf0,0x11,0xf0,0,0x1b,0xf0,0x11,0xf0,0])
        }
        for (index, display) in order.enumerated() {
            let pts = start + display * 3_750
            let dts = start - 7_500 + index * 3_750
            let nals = (other ? [] : [[UInt8(9),0xf0]]) + picture(index, other: other)
            let data = encode(nals, annexB: true)
            var bytes: [UInt8] = [0, 0, 1, other ? 0xfd : 0xe0] + word(data.count + 13) + [0x80, 0xc0, 10]
            bytes += clock(pts, type: 0x30) + clock(dts, type: 0x10) + data
            var first = true
            while !bytes.isEmpty {
                let n = min(bytes.count, 184)
                result += [0, 0, 0, 0, 0x47, first ? 0x50 : 0x10, other ? 0x12 : 0x11, (n == 184 ? 0x10 : 0x30) | counter]
                if n < 184 { result += [UInt8(183 - n)] + [UInt8](repeating: 0, count: 183 - n) }
                result += bytes.prefix(n)
                bytes.removeFirst(n)
                first = false
                counter = (counter + 1) & 15
            }
        }
        return result
    }

}

@Suite("Two-view AVC decoding and fallback", .serialized)
struct NativeEngineMVCTests {
    @Test func realPicturesHaveBothEyesAndOriginalPresentationTimes() throws {
        for separate in [true, false] {
            let decoder = try NativeMVCDecoder(width: 32, height: 16, timeBase: AVRational(num: 1, den: 90_000),
                period: CMTime(value: 1, timescale: 24), parameters: [])
            var pairing = NativeMVCPairing()
            var frames = [CMSampleBuffer]()
            for (index, display) in MVCFixture.order.enumerated() {
                let pts = Int64(30_000 + 3_750 * display)
                let primary = MVCFixture.picture(index, other: false)
                let secondary = MVCFixture.picture(index, other: true)
                let packets = separate ? [secondary, primary] : [primary + secondary]
                for (i, packet) in packets.enumerated() {
                    let bytes = MVCFixture.encode(packet, annexB: separate)
                    let nals = try bytes.withUnsafeBufferPointer { try NativeMVCNAL.split($0, lengthSize: separate ? 0 : 4) }
                    for unit in try pairing.append(nals, pts: pts, duration: 3_750, secondary: separate && i == 0) {
                        frames += try decoder.decode(unit)
                    }
                }
            }
            frames += try decoder.decode(nil)
            try #require(frames.count == 3)
            for (index, frame) in frames.enumerated() {
                #expect(CMSampleBufferGetPresentationTimeStamp(frame) == CMTime(value: Int64(30_000 + 3_750 * index), timescale: 90_000))
                #expect(CMSampleBufferGetDuration(frame) == CMTime(value: 1, timescale: 24))
                let image = try #require(CMSampleBufferGetImageBuffer(frame))
                try #require(CVPixelBufferGetWidth(image) == 64 && CVPixelBufferGetHeight(image) == 16)
                try #require(CVPixelBufferLockBaseAddress(image, .readOnly) == kCVReturnSuccess)
                defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
                let y = try #require(CVPixelBufferGetBaseAddressOfPlane(image, 0)).assumingMemoryBound(to: UInt8.self)
                let uv = try #require(CVPixelBufferGetBaseAddressOfPlane(image, 1)).assumingMemoryBound(to: UInt8.self)
                #expect(y[0] == UInt8(31 + index * 20) && y[32] == UInt8(63 + index * 20))
                #expect(y[31] == y[0] + 1 && y[63] == y[32] + 1)
                #expect(uv[0] == 95 && uv[1] == 165 && uv[32] == 96 && uv[33] == 164)
            }
        }
    }

    @Test func primaryDecodeOrderWinsAndSeekingDropsUnmatchedViews() throws {
        var pairs = NativeMVCPairing()
        let left = try [NativeMVCNAL([0x6e,0,0,5]), NativeMVCNAL([0x65,1])]
        let right = try [NativeMVCNAL([0x6f,128]), NativeMVCNAL([0x74,0,0,0x85,1])]
        _ = try pairs.append(left, pts: 500, duration: 40)
        _ = try pairs.append(left, pts: 460, duration: 40)
        #expect(try pairs.append(right, pts: 460, duration: 0, secondary: true).isEmpty)
        let complete = try pairs.append(right, pts: 500, duration: 0, secondary: true)
        #expect(complete.map(\.pts) == [500, 460])
        #expect(complete.first?.nals.map(\.kind) == [15, 14, 5, 20])
        _ = try pairs.append(right, pts: 800, duration: 0, secondary: true)
        pairs = NativeMVCPairing()
        #expect(try pairs.append(left, pts: 800, duration: 40).isEmpty)
        #expect(throws: NativeMVCFallback.incomplete) {
            for i in 1...16 { _ = try pairs.append(left, pts: Int64(800 + i), duration: 40) }
        }
        let svc = try [NativeMVCNAL([0x74,0x80,0,0x45,1])]
        #expect(throws: NativeMVCFallback.unsupported) {
            var fresh = NativeMVCPairing()
            _ = try fresh.append(left + svc, pts: 0, duration: 1)
        }
    }

    @Test func joinedTransportHandlesSubpathClocksWrapAndSeek() throws {
        let list = try NativeDiscPlaylist(MVCFixture.playlist(right: true))
        #expect(list.baseIsRight && list.companions[0]?.clip == "00017")
        #expect(try !NativeDiscPlaylist(MVCFixture.playlist(right: false)).baseIsRight)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".m2ts")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(MVCFixture.transport()).write(to: url)
        let file = try NativeDiscFile(url)
        let input = try NativeDiscInput(grant: NativeDiscGrant(url), files: [(file, false)], playlist: list, companions: [0: file])
        let view = try NativeMVCDiscView(input)
        #expect(view.baseIsRight)
        for (i, slot) in MVCFixture.order.enumerated() {
            let units = try view.read(pts: Int64(slot * 3_750), cancelled: { false })
            #expect(units.map(\.bytes) == MVCFixture.picture(i, other: true))
        }
        view.reset()
        #expect(try view.read(pts: 3_750, cancelled: { false }).map(\.bytes) == MVCFixture.picture(2, other: true))
        #expect(NativeMVCTransport.distance(9, 0x1_ffff_ffff) == 10)
        #expect(NativeMVCTransport.distance(0x1_ffff_ffff, 9) == -10)
    }

    @Test func scrambledOrBrokenSecondViewCannotProduceAPair() throws {
        for protected in [true, false] {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".ssif")
            defer { try? FileManager.default.removeItem(at: url) }
            var bytes = MVCFixture.transport()
            bytes[192 + 7] ^= protected ? 0x80 : 1
            try Data(bytes).write(to: url)
            let reader = try NativeMVCTransport(file: NativeDiscFile(url))
            if protected {
                #expect(throws: NativeDiscSource.Failure.encrypted) { try reader.read(pts: 180_000, cancelled: { false }) }
            } else {
                #expect(throws: NativeMVCFallback.incomplete) { try reader.read(pts: 180_000, cancelled: { false }) }
            }
        }
    }

    @Test func filePipelineDemuxesBothTrackArrangementsAndFallsBackWithoutLosingFrames() async throws {
        for (split, missing) in [(false, false), (true, false), (true, true)] {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mkv")
            defer { try? FileManager.default.removeItem(at: url) }
            try MVCFixture.matroska(split: split, missing: missing).write(to: url)
            let input = try await Task.detached {
                try NativeMediaInput(reader: NativeMediaFileReader(url: url), container: .matroska)
            }.value
            let pipe = NativeEnginePipeline(input: input, hardwareDecodingEnabled: false)
            defer { pipe.stop() }
            let opened = try await Task.detached { try pipe.open() }.value
            try #require(opened.audioTracks.isEmpty && opened.stereo?.fullResolutionPerEye == true)
            pipe.start(at: 0)
            let result = try await frames(pipe)
            #expect(result.ticks == [0, 3_600, 7_200])
            #expect(result.widths.last == (missing ? 32 : 64))
            #expect(pipe.baseViewReason == (missing ? .incomplete : nil))
        }
    }

    @Test func pairedPlaylistAndInterleavedFileProduceFullWidthStereo() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("BDMV")
        let stream = folder.appendingPathComponent("STREAM")
        let playlist = folder.appendingPathComponent("PLAYLIST")
        try FileManager.default.createDirectory(at: stream, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: playlist, withIntermediateDirectories: true)
        let index = folder.appendingPathComponent("index.bdmv")
        try Data("INDX0200".utf8).write(to: index)
        let base = MVCFixture.transport(other: false, start: 90_000)
        let other = MVCFixture.transport()
        let mpls = MVCFixture.playlist(right: true)
        try Data(base).write(to: stream.appendingPathComponent("00042.m2ts"))
        try Data(other).write(to: stream.appendingPathComponent("00017.m2ts"))
        try Data(mpls).write(to: playlist.appendingPathComponent("00000.mpls"))
        let ssif = root.appendingPathComponent("00042.ssif")
        let interleaved = MVCFixture.transport(start: 90_000)
        try #require(base.count == 384 + interleaved.count)
        var joined = Data(base.prefix(384))
        for i in stride(from: 0, to: interleaved.count, by: 192) {
            joined += interleaved[i..<(i + 192)]
            joined += base[(384 + i)..<(384 + i + 192)]
        }
        try joined.write(to: ssif)
        let image = root.appendingPathComponent("stereo.iso")
        try DiscFixture.image(clip: base, playlist: mpls, dependent: other).write(to: image)
        for url in [index, image, ssif] {
            let original = StreamInfo(streamURL: url, quality: .unknown, codec: .unknown, audio: .unknown,
                source: .unknown, hdr: .sdr, fileName: url.lastPathComponent, sizeBytes: nil, debridService: "local")
            let prepared = try await NativeDiscSource.prepare(original, under: url == index ? root : url)
            let input = try await NativeEngineSource.openTask(prepared).value
            let pipe = NativeEnginePipeline(input: input, hardwareDecodingEnabled: false)
            defer { pipe.stop() }
            let opened = try await Task.detached { try pipe.open() }.value
            try #require(opened.audioTracks.isEmpty && opened.stereo?.fullResolutionPerEye == true, "Source: \(url.lastPathComponent)")
            #expect(opened.stereo?.rightEyeFirst == (url != ssif), "Source: \(url.lastPathComponent)")
            pipe.start(at: 0)
            let first = try await frames(pipe)
            #expect(first.ticks == [0, 3_750, 7_500], "Source: \(url.lastPathComponent)")
            #expect(first.widths == [64, 64, 64], "Source: \(url.lastPathComponent)")
            #expect(pipe.baseViewReason == nil, "Source: \(url.lastPathComponent)")
            pipe.seek(to: 0.04)
            let resumed = try await frames(pipe)
            #expect(resumed.ticks == [3_750, 7_500], "Source: \(url.lastPathComponent)")
            #expect(resumed.widths == [64, 64], "Source: \(url.lastPathComponent)")
            #expect(pipe.baseViewReason == nil, "Source: \(url.lastPathComponent)")
        }
    }

    private func frames(_ pipe: NativeEnginePipeline) async throws -> (ticks: [Int64], widths: [Int]) {
        var ticks = [Int64](), widths = [Int]()
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if let frame = pipe.video.pop() {
                let image = try #require(CMSampleBufferGetImageBuffer(frame))
                ticks.append(CMTimeConvertScale(CMSampleBufferGetPresentationTimeStamp(frame),
                                                timescale: 90_000, method: .default).value)
                widths.append(CVPixelBufferGetWidth(image))
            } else if pipe.video.isDrained {
                break
            } else {
                try await Task.sleep(for: .milliseconds(10))
            }
        }
        return (ticks, widths)
    }

    @Test func unsupportedFieldPicturesAndAdditionalViewsNeverProduceStereo() throws {
        let format = try #require(avformat_alloc_context())
        defer { avformat_free_context(format) }
        let stream = try #require(avformat_new_stream(format, nil))
        let parameters = try #require(stream.pointee.codecpar)
        parameters.pointee.codec_type = AVMEDIA_TYPE_VIDEO
        parameters.pointee.codec_id = AV_CODEC_ID_H264
        parameters.pointee.width = 1920
        parameters.pointee.height = 1080
        parameters.pointee.field_order = AV_FIELD_TT
        #expect(throws: NativeMVCFallback.interlaced) { try NativeMVCPlayback(stream: stream, other: nil, disc: nil) }
        parameters.pointee.field_order = AV_FIELD_PROGRESSIVE
        parameters.pointee.bits_per_raw_sample = 10
        #expect(throws: NativeMVCFallback.unsupported) { try NativeMVCPlayback(stream: stream, other: nil, disc: nil) }
        var join = NativeMVCPairing()
        let three = try [NativeMVCNAL([0x65,1]), NativeMVCNAL([0x74,0,0,0x45,1]), NativeMVCNAL([0x74,0,0,0x85,1])]
        #expect(throws: NativeMVCFallback.unsupported) { try join.append(three, pts: 0, duration: 1) }
    }

    @Test func onlySustainedOverrunFallsBack() {
        var budget = NativeMVCBudget()
        let ordinary = [0.09] + Array(repeating: 0.01, count: 15)
        let slow = Array(repeating: 0.06, count: 16)
        let transitions = (ordinary + slow).map { budget.exceeded(seconds: $0, duration: 0.04) }
        #expect(transitions.dropLast().allSatisfy { !$0 })
        #expect(transitions.last == true)
    }

    @Test func decodedLayoutWinsOverMisleadingHalfWidthName() {
        let name = "A movie HSBS.mkv"
        for full in [false, true] {
            let stereo = NativeStereoLayout(packing: .sideBySide, rightEyeFirst: true, fullResolutionPerEye: full)
            let format = PlayerPictureFormat(name: name, container: nil, stereo: stereo, baseView: false)
            let packing = format.packing(name: name, frame: CGSize(width: 1280, height: 480))
            #expect(packing?.isHalf == !full)
            #expect(packing?.rightEyeFirst == true)
            #expect(packing?.eyeDisplaySize(width: 1280, height: 480).width == (full ? 640 : 1280))
        }
    }
}
