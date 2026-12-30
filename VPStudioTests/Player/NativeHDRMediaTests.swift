import AVFoundation
import CoreVideo
import CryptoKit
import Foundation
import Libavcodec
import Libavformat
import Libavutil
import Testing
@testable import VPStudio

@Suite("Native HDR source colour and pictures", .serialized)
struct NativeHDRMediaTests {
    static let sources = ["HDR10", "HLG"]

    @Test func untaggedWideGamutCannotSilentlyBecomeAnSDRVariant() {
        var parameters = AVCodecParameters()
        parameters.codec_id = AV_CODEC_ID_HEVC; parameters.profile = FF_PROFILE_HEVC_MAIN_10
        parameters.format = AV_PIX_FMT_YUV420P10LE.rawValue
        parameters.color_primaries = AVCOL_PRI_BT2020; parameters.color_space = AVCOL_SPC_BT2020_NCL
        parameters.color_trc = AVCOL_TRC_UNSPECIFIED
        #expect(!NativeMediaVODSession.supportsNativeVideo(parameters, hasHDRMetadata: false, hasUnsupportedHDR: false))
        parameters.color_trc = AVCOL_TRC_ARIB_STD_B67
        #expect(NativeMediaVODSession.supportsNativeVideo(parameters, hasHDRMetadata: false, hasUnsupportedHDR: false))
    }


    @Test func nativeHDRRequiresActualMainTenColourAndSupportedMetadata() {
        var parameters = AVCodecParameters()
        parameters.codec_id = AV_CODEC_ID_HEVC
        parameters.profile = FF_PROFILE_HEVC_MAIN_10
        parameters.format = AV_PIX_FMT_YUV420P10LE.rawValue
        parameters.color_primaries = AVCOL_PRI_BT2020
        parameters.color_space = AVCOL_SPC_BT2020_NCL
        for transfer in [AVCOL_TRC_SMPTE2084, AVCOL_TRC_ARIB_STD_B67] {
            parameters.color_trc = transfer
            #expect(NativeMediaVODSession.supportsNativeVideo(parameters, hasHDRMetadata: true, hasUnsupportedHDR: false))
            #expect(!NativeMediaVODSession.supportsNativeVideo(parameters, hasHDRMetadata: true, hasUnsupportedHDR: true))
            var bad = parameters; bad.codec_id = AV_CODEC_ID_H264
            #expect(!NativeMediaVODSession.supportsNativeVideo(bad, hasHDRMetadata: true, hasUnsupportedHDR: false))
            bad = parameters; bad.profile = FF_PROFILE_HEVC_MAIN
            #expect(!NativeMediaVODSession.supportsNativeVideo(bad, hasHDRMetadata: true, hasUnsupportedHDR: false))
            bad = parameters; bad.format = AV_PIX_FMT_YUV420P.rawValue
            #expect(!NativeMediaVODSession.supportsNativeVideo(bad, hasHDRMetadata: true, hasUnsupportedHDR: false))
            bad = parameters; bad.color_primaries = AVCOL_PRI_BT709
            #expect(!NativeMediaVODSession.supportsNativeVideo(bad, hasHDRMetadata: true, hasUnsupportedHDR: false))
            bad = parameters; bad.color_space = AVCOL_SPC_BT709
            #expect(!NativeMediaVODSession.supportsNativeVideo(bad, hasHDRMetadata: true, hasUnsupportedHDR: false))
        }
        parameters.color_trc = AVCOL_TRC_BT709
        #expect(!NativeMediaVODSession.supportsNativeVideo(parameters, hasHDRMetadata: true, hasUnsupportedHDR: false))
    }

    @Test(arguments: sources)
    func wholeMovieRetainsEveryCodedPictureWithoutVideoReencoding(kind: String) async throws {
        try await Task.detached {
            let fixture = try Self.produce(kind, wholeMovie: true)
            let original = try Self.codedPictures(Self.source(kind))
            let native = try Self.codedPictures(fixture.url)
            #expect(original.count == 960 && native.count == 960)
            #expect(native.hash == original.hash)
            #expect(native.parameters == 0)
            let record = ["sourceVCLSHA256": original.hash, "nativeVCLSHA256": native.hash, "pictureCount": String(native.count)]
            try JSONEncoder().encode(record).write(to: fixture.url.deletingPathExtension().appendingPathExtension("vcl.json"))
            print("NATIVE_HDR_PAYLOAD kind=\(kind) pictures=\(native.count) identicalVCL=\(native.hash == original.hash) inBandParameters=\(native.parameters)")
        }.value
    }

    @MainActor @Test(arguments: sources)
    func actualMuxed4KMovieRetainsColourAndNativeTenBitPictures(kind: String) async throws {
        print("NATIVE_HDR_PHASE stage=mux.begin kind=\(kind)")
        let fixture = try await Task.detached { try Self.produce(kind) }.value
        print("NATIVE_HDR_PHASE stage=mux.complete kind=\(kind)")
        let packets = try await Task.detached { try Self.firstPacketTypes(fixture.url) }.value
        #expect(!packets.contains { [32, 33, 34].contains($0) }, "hvc1 must not blindly retain repeated in-band parameter sets")
        let asset = AVURLAsset(url: fixture.url)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        print("NATIVE_HDR_PHASE stage=native-decode.begin kind=\(kind)")
        let record = try await Task.detached {
            let reader = try AVAssetReader(asset: asset)
            reader.timeRange = CMTimeRange(start: .zero, duration: CMTime(seconds: 1, preferredTimescale: 1_000))
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            ])
            reader.add(output); try #require(reader.startReading())
            defer { reader.cancelReading() }
            let sample = try #require(output.copyNextSampleBuffer())
            let picture = try #require(CMSampleBufferGetImageBuffer(sample))
            try #require(CVPixelBufferGetPixelFormatType(picture) == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange)
            try #require(CVPixelBufferGetWidth(picture) == 3_840 && CVPixelBufferGetHeight(picture) == 2_160)
            CVPixelBufferLockBaseAddress(picture, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(picture, .readOnly) }
            let row = try #require(CVPixelBufferGetBaseAddressOfPlane(picture, 0))
                .advanced(by: 1_080 * CVPixelBufferGetBytesPerRowOfPlane(picture, 0)).assumingMemoryBound(to: UInt16.self)
            let values = (0..<3_840).map { row[$0] >> 6 }
            let bytes = values.withUnsafeBytes { Data($0) }
            try bytes.write(to: fixture.url.deletingPathExtension().appendingPathExtension("native-row.u16le"))
            let format = try #require(CMSampleBufferGetFormatDescription(sample))
            let primaries = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_ColorPrimaries).map { String(describing: $0) } ?? "none"
            let transfer = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_TransferFunction).map { String(describing: $0) } ?? "none"
            return HDRNativeRecord(time: CMSampleBufferGetPresentationTimeStamp(sample).seconds,
                width: CVPixelBufferGetWidth(picture), height: CVPixelBufferGetHeight(picture),
                format: CVPixelBufferGetPixelFormatType(picture), primaries: primaries, transfer: transfer,
                lumaLevels: Set(values).count, minimum: Int(values.min()!), maximum: Int(values.max()!),
                firstPacketNALTypes: packets)
        }.value
        try JSONEncoder().encode(record).write(to: fixture.url.deletingPathExtension().appendingPathExtension("native.json"))
        print("NATIVE_HDR_NATIVE kind=\(kind) time=\(record.time) size=\(record.width)x\(record.height) format=\(record.format) primaries=\(record.primaries) transfer=\(record.transfer) levels=\(record.lumaLevels)")
        #expect(record.primaries == kCVImageBufferColorPrimaries_ITU_R_2020 as String)
        #expect(record.transfer == (kind == "HDR10" ? kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ : kCVImageBufferTransferFunction_ITU_R_2100_HLG) as String)
        #expect(record.lumaLevels > 256)
        print("NATIVE_HDR_PHASE stage=native-decode.complete kind=\(kind)")
    }

    @MainActor @Test(arguments: sources)
    func normalPreparerPublishesActualHDRSourceAsNativeHLS(kind: String) async throws {
        let source = try Self.source(kind)
        let stream = Fixtures.stream(url: source.absoluteString, quality: .uhd4k, codec: .h265,
            hdr: kind == "HDR10" ? .hdr10 : .hlg, fileName: source.lastPathComponent, debridService: "local")
        print("NATIVE_HDR_PHASE stage=prepare.begin kind=\(kind)")
        let prepared = try await AVPlayerEngine(resolveStream: { $0 }).prepare(stream: stream, remuxMatroska: true, sourceTime: 14.75,
            makePlayer: silentFixturePlayer)
        let player = try #require(prepared.avPlayer)
        let item = try #require(player.currentItem as? NativeMediaVODPlayerItem)
        let owner = item.nativeMediaSession
        do {
            let master = try await owner.resource(.master)
            let text = try #require(String(data: master, encoding: .utf8))
            try master.write(to: Self.root().appendingPathComponent(kind + "-master.m3u8"))
            print("NATIVE_HDR_CAPABILITY eligible=\(AVPlayer.eligibleForHDRPlayback) modes=\(AVPlayer.availableHDRModes.rawValue)")
            try await AVPlayerEngine.waitUntilItemReady(player: player, timeout: 18)
            #expect(text.contains("VIDEO-RANGE=\(kind == "HDR10" ? "PQ" : "HLG")"))
            #expect(text.contains("RESOLUTION=3840x2160") && text.contains("hvc1.2."))
            let audio = try #require(try await item.asset.loadMediaSelectionGroup(for: .audible))
            let subtitles = try #require(try await item.asset.loadMediaSelectionGroup(for: .legible))
            #expect(audio.options.count == 1 && subtitles.options.count == 2)
            try master.write(to: Self.root().appendingPathComponent(kind + "-master.m3u8"))
            await AVPlayerEngine.discardPreparedSession(prepared)
            #expect(owner.snapshot.stopped && owner.snapshot.activeJobs == 0)
            print("NATIVE_HDR_PHASE stage=prepare.complete kind=\(kind)")
        } catch {
            print("NATIVE_HDR_FAILURE kind=\(kind) itemDomain=\((item.error as NSError?)?.domain ?? "none") itemCode=\((item.error as NSError?)?.code ?? 0)")
            await Self.diagnosePlaylists(owner: owner, kind: kind)
            owner.stop(); await AVPlayerEngine.discardPreparedSession(prepared); await owner.shutdown()
            throw error
        }
    }

    #if os(visionOS)
    @MainActor @Test(arguments: sources, ["app-none", "app-monitor"])
    func mountedExpandedHDRMovieKeepsSourceClockSeekAndSelection(kind: String, variant: String) async throws {
        let diagnostic = kind + "-" + variant
        let source = try Self.source(kind)
        let stream = Fixtures.stream(url: source.absoluteString, quality: .uhd4k, codec: .h265,
            hdr: kind == "HDR10" ? .hdr10 : .hlg, fileName: source.lastPathComponent, debridService: "local")
        print("NATIVE_HDR_PHASE stage=mounted.prepare kind=\(kind)")
        let prepared = try await AVPlayerEngine(resolveStream: { $0 }).prepare(stream: stream, remuxMatroska: true, sourceTime: 3,
            makePlayer: silentFixturePlayer)
        let player = try #require(prepared.avPlayer), item = try #require(player.currentItem as? NativeMediaVODPlayerItem)
        let owner = item.nativeMediaSession
        // Explicit x420 readback changes the expanded rendering pipeline in
        // this runtime, including with plain AVKit. Keep native precision in
        // the separate AVAssetReader control; exercise the real app monitor here.
        let monitor = variant == "app-monitor" ? AVPlayerEngine.makeDecodedFrameMonitor(for: player) : nil
        player.isMuted = true
        defer { monitor?.detach() }
        var host: VODNativePresentationHost?
        do {
            player.setMediaSelectionCriteria(AVPlayerMediaSelectionCriteria(preferredLanguages: ["en"], preferredMediaCharacteristics: nil), forMediaCharacteristic: .audible)
            player.setMediaSelectionCriteria(AVPlayerMediaSelectionCriteria(preferredLanguages: ["en"], preferredMediaCharacteristics: nil), forMediaCharacteristic: .legible)
            try await AVPlayerEngine.waitUntilItemReady(player: player, timeout: 18)
            let audio = try #require(try await item.asset.loadMediaSelectionGroup(for: .audible))
            let subtitles = try #require(try await item.asset.loadMediaSelectionGroup(for: .legible))
            let english = try #require(subtitles.options.first { $0.extendedLanguageTag == "en" })
            item.select(english, in: subtitles)
            player.play()
            try await AVPlayerEngine.waitUntilReady(player: player, isMountedSurfaceReady: { true }, timeout: 18, onState: { _, _ in })
            try #require(await AVPlayerSeekRequest(player: player, to: 3).wait() == .completed)
            let presentation = try VODNativePresentationHost(player: player, subtitles: subtitles, usesAppPresentation: true)
            host = presentation
            try #require(await presentation.expand(player: player))
            let start = player.currentTime().seconds, began = ContinuousClock.now
            print("NATIVE_HDR_PHASE stage=mounted.expanded kind=\(diagnostic) time=\(start)")
            while player.currentTime().seconds - start < 30 {
                try #require(ContinuousClock.now - began < .seconds(45), "Expanded actual HDR movie must keep progressing")
                _ = monitor?.pollForNewDecodedFrame()
                try await Task.sleep(for: .milliseconds(50))
            }
            print("NATIVE_HDR_PHASE stage=mounted.sustained kind=\(diagnostic) start=\(start) time=\(player.currentTime().seconds)")
            player.pause()
            try #require(await AVPlayerSeekRequest(player: player, to: 14.75, refreshesPausedRendering: true).wait() == .completed)
            let paused = player.currentTime().seconds
            #expect(player.rate == 0 && abs(player.currentTime().seconds - 14.75) < 0.002)
            #expect(item.currentMediaSelection.selectedMediaOption(in: subtitles) == english)
            #expect(audio.options.count == 1 && subtitles.options.count == 2)
            print("NATIVE_HDR_PHASE stage=paused.hold kind=\(diagnostic) time=\(paused) selected=\(item.currentMediaSelection.selectedMediaOption(in: subtitles)?.displayName ?? "Off")")
            try await Task.sleep(for: .seconds(20))
            #expect(player.rate == 0 && player.currentItem === item)
            await presentation.collapse()
            let returned = player.currentTime().seconds
            #expect(abs(returned - paused) < 0.05 && player.rate == 0)
            #expect(item.currentMediaSelection.selectedMediaOption(in: subtitles) == english)
            await presentation.close()
            await AVPlayerEngine.discardPreparedSession(prepared)
            #expect(owner.snapshot.stopped && owner.snapshot.activeJobs == 0 && owner.snapshot.cacheBytes == 0)
            print("NATIVE_HDR_PHASE stage=mounted.complete kind=\(diagnostic)")
        } catch {
            print("NATIVE_HDR_PHASE stage=mounted.failure kind=\(kind) time=\(player.currentTime().seconds)")
            owner.stop(); player.pause(); await host?.close()
            await AVPlayerEngine.discardPreparedSession(prepared); await owner.shutdown()
            throw error
        }
    }

    #endif

    @MainActor private static func diagnosePlaylists(owner: NativeMediaVODSession, kind: String) async {
        for mode in ["declared-relative", "undeclared-relative", "declared-absolute", "declared-cadence"] {
            do {
                let address = HDRProbeAddress()
                let server = try NativeMediaLoopbackServer { resource in
                    let bytes = try await owner.resource(resource)
                    switch resource {
                    case .master, .playlist:
                        var text = String(decoding: bytes, as: UTF8.self)
                        if mode == "undeclared-relative" {
                            text = text.replacingOccurrences(of: ",VIDEO-RANGE=PQ", with: "").replacingOccurrences(of: ",VIDEO-RANGE=HLG", with: "")
                        }
                        if mode == "declared-cadence", !text.contains("FRAME-RATE=") { text = text.replacingOccurrences(of: "RESOLUTION=3840x2160", with: "RESOLUTION=3840x2160,FRAME-RATE=24.000") }
                        if mode == "declared-absolute", let base = address.base {
                            let parent = base.deletingLastPathComponent().appendingPathComponent(resource.path).deletingLastPathComponent()
                            text = text.components(separatedBy: "\n").map { line in
                                if !line.isEmpty, !line.hasPrefix("#") { return parent.appendingPathComponent(line).absoluteString }
                                guard let start = line.range(of: "URI=\""), let end = line[start.upperBound...].firstIndex(of: "\"") else { return line }
                                let path = String(line[start.upperBound..<end])
                                return String(line[..<start.upperBound]) + parent.appendingPathComponent(path).absoluteString + line[end...]
                            }.joined(separator: "\n")
                        }
                        return Data(text.utf8)
                    default: return bytes
                    }
                }
                let url = try await server.start(); address.base = url
                let item = AVPlayerItem(url: url), player = silentFixturePlayer(item)
                defer { player.pause(); player.replaceCurrentItem(with: nil); server.stop() }
                var outcome = "ready"
                do { try await AVPlayerEngine.waitUntilItemReady(player: player, timeout: 12) }
                catch { outcome = "failed" }
                print("NATIVE_HDR_DIAGNOSTIC kind=\(kind) mode=\(mode) outcome=\(outcome) domain=\((item.error as NSError?)?.domain ?? "none") code=\((item.error as NSError?)?.code ?? 0) requests=\(server.snapshot.acceptedRequests)")
            } catch { print("NATIVE_HDR_DIAGNOSTIC kind=\(kind) mode=\(mode) setup=failed") }
        }
    }

    private static func source(_ kind: String) throws -> URL {
        try #require(Bundle(for: HDRBundleMarker.self).url(forResource: "NativeMedia4K\(kind)Clock", withExtension: "mkv"))
    }

    private static func root() throws -> URL {
        let path = try #require(FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first).appendingPathComponent("NativeHDRQA", isDirectory: true)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        return path
    }

    private static func produce(_ kind: String, wholeMovie: Bool = false) throws -> (url: URL, initialization: Data) {
        let reader = try NativeMediaFileReader(url: source(kind))
        let input = try NativeMediaInput(reader: reader)
        let record = try input.withContext { context -> [String: Int] in
            let stream = try #require(context.pointee.streams[0]), p = try #require(stream.pointee.codecpar).pointee
            let streamTypes = (0..<Int(stream.pointee.nb_side_data)).compactMap { stream.pointee.side_data?[$0].type.rawValue }
            let codedTypes = (0..<Int(p.nb_coded_side_data)).compactMap { p.coded_side_data?[$0].type.rawValue }
            print("NATIVE_HDR_INPUT kind=\(kind) primaries=\(p.color_primaries.rawValue) transfer=\(p.color_trc.rawValue) matrix=\(p.color_space.rawValue) depth=\(p.bits_per_raw_sample) streamSide=\(streamTypes) codedSide=\(codedTypes)")
            return ["primaries": Int(p.color_primaries.rawValue), "transfer": Int(p.color_trc.rawValue), "matrix": Int(p.color_space.rawValue), "depth": Int(p.bits_per_raw_sample)]
        }
        let folder = try root()
        try JSONEncoder().encode(record).write(to: folder.appendingPathComponent(kind + "-input.json"))
        let producer = try NativeMediaRemuxProducer(input: input)
        var initialization: Data?, fragment = Data()
        try producer.runWhile { event in
            switch event {
            case .initialization(let value) where value.trackIndex == 0: initialization = value.bytes
            case .fragment(let value) where value.trackIndex == 0:
                try #require(value.bytes.count <= 8 * 1_024 * 1_024 - fragment.count)
                fragment.append(value.bytes)
            default: break
            }
            return wholeMovie || fragment.isEmpty
        }
        let header = try #require(initialization)
        try #require(!fragment.isEmpty)
        let url = folder.appendingPathComponent(kind + (wholeMovie ? "-whole-movie.mp4" : "-first-fragment.mp4"))
        try (header + fragment).write(to: url)
        try header.write(to: folder.appendingPathComponent(kind + "-init.mp4"))
        print("NATIVE_HDR_INIT kind=\(kind) colr=\(header.range(of: Data("colr".utf8)) != nil) mdcv=\(header.range(of: Data("mdcv".utf8)) != nil) clli=\(header.range(of: Data("clli".utf8)) != nil)")
        return (url, header)
    }

    private static func codedPictures(_ url: URL) throws -> (count: Int, hash: String, parameters: Int) {
        var context: UnsafeMutablePointer<AVFormatContext>?, packet = av_packet_alloc()
        defer { av_packet_free(&packet); avformat_close_input(&context) }
        try #require(avformat_open_input(&context, url.path, nil, nil) >= 0)
        let input = try #require(context), value = try #require(packet)
        try #require(avformat_find_stream_info(input, nil) >= 0)
        let codec = try #require(input.pointee.streams[0]?.pointee.codecpar)
        try #require(codec.pointee.extradata_size >= 23)
        let config = try #require(codec.pointee.extradata), width = Int(config[21] & 3) + 1
        var hash = SHA256(), count = 0, parameters = 0
        while true {
            let result = av_read_frame(input, value)
            if result == -541_478_725 { break }
            try #require(result >= 0)
            defer { av_packet_unref(value) }
            guard value.pointee.stream_index == 0 else { continue }
            let bytes = try #require(value.pointee.data), size = Int(value.pointee.size)
            var offset = 0
            while offset < size {
                try #require(width <= size - offset)
                var length = 0
                for index in 0..<width { length = length * 256 + Int(bytes[offset + index]) }
                offset += width
                try #require(length >= 2 && length <= size - offset)
                let type = Int(bytes[offset] >> 1 & 63)
                if type < 32 {
                    try #require(count < 2_000)
                    hash.update(data: Data(SHA256.hash(data: Data(bytes: bytes.advanced(by: offset), count: length))))
                    count += 1
                } else if [32, 33, 34].contains(type) { parameters += 1 }
                offset += length
            }
        }
        return (count, hash.finalize().map { String(format: "%02x", $0) }.joined(), parameters)
    }

    private static func firstPacketTypes(_ url: URL) throws -> [Int] {
        var context: UnsafeMutablePointer<AVFormatContext>?, packet = av_packet_alloc()
        defer { av_packet_free(&packet); avformat_close_input(&context) }
        try #require(avformat_open_input(&context, url.path, nil, nil) >= 0)
        let input = try #require(context), value = try #require(packet)
        try #require(avformat_find_stream_info(input, nil) >= 0 && av_read_frame(input, value) >= 0)
        let config = try #require(input.pointee.streams[0]?.pointee.codecpar?.pointee.extradata)
        let width = Int(config[21] & 3) + 1
        let bytes = try #require(value.pointee.data), count = Int(value.pointee.size)
        var offset = 0, types: [Int] = []
        while offset < count {
            try #require(width <= count - offset)
            var size = 0
            for index in 0..<width { size = size * 256 + Int(bytes[offset + index]) }
            offset += width
            try #require(size >= 2 && size <= count - offset)
            types.append(Int(bytes[offset] >> 1 & 63)); offset += size
        }
        return types
    }
}

private struct HDRNativeRecord: Codable, Sendable {
    let time: Double
    let width: Int
    let height: Int
    let format: OSType
    let primaries: String
    let transfer: String
    let lumaLevels: Int
    let minimum: Int
    let maximum: Int
    let firstPacketNALTypes: [Int]
}

private final class HDRBundleMarker: NSObject {}

private final class HDRProbeAddress: @unchecked Sendable {
    private let lock = NSLock()
    private var value: URL?
    var base: URL? {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}
