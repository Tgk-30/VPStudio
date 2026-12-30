import AVFoundation
import CoreVideo
import CryptoKit
import Foundation
import Libavcodec
import Libavutil
import Testing
@testable import VPStudio

@Suite("Native open-GOP HEVC pictures and source clocks", .serialized)
struct NativeOpenGOPMediaTests {
    @Test func conversionDoesNotSilentlyReduceHDRChromaDepthRangeOrDimensions() {
        var source = AVCodecParameters()
        source.codec_type = AVMEDIA_TYPE_VIDEO; source.codec_id = AV_CODEC_ID_HEVC
        source.profile = FF_PROFILE_HEVC_MAIN
        source.width = 1_280; source.height = 720; source.format = AV_PIX_FMT_YUV420P.rawValue
        source.color_range = AVCOL_RANGE_MPEG; source.color_trc = AVCOL_TRC_BT709
        source.color_primaries = AVCOL_PRI_BT709; source.color_space = AVCOL_SPC_BT709
        #expect(NativeVideoRendition.supports(source))
        for format in [AV_PIX_FMT_YUV420P10LE, AV_PIX_FMT_YUV422P, AV_PIX_FMT_YUV444P] {
            var changed = source; changed.format = format.rawValue
            #expect(!NativeVideoRendition.supports(changed))
        }
        for transfer in [AVCOL_TRC_SMPTE2084, AVCOL_TRC_ARIB_STD_B67, AVCOL_TRC_UNSPECIFIED] {
            var changed = source; changed.color_trc = transfer
            #expect(!NativeVideoRendition.supports(changed))
        }
        for range in [AVCOL_RANGE_JPEG, AVCOL_RANGE_UNSPECIFIED] {
            var changed = source; changed.color_range = range
            #expect(!NativeVideoRendition.supports(changed))
        }
        for width: Int32 in [0, 1_281, 8_192] {
            var changed = source; changed.width = width
            #expect(!NativeVideoRendition.supports(changed))
        }
    }

    @Test func conversionRejectsContradictoryCadenceAndHonoursCancellation() async throws {
        try await Task.detached {
            let cancelled = try NativeMediaInput(reader: NativeMediaFileReader(url: Self.source()))
            #expect(throws: NativeVideoRendition.Failure.cancelled) {
                try NativeVideoRendition.produce(input: cancelled, trackIndex: 0, interval: 0..<2,
                    fragmentIndex: 1, timestampShiftMicroseconds: 83_000, isCancelled: { true })
            }
            let contradictory = try NativeMediaInput(reader: NativeMediaFileReader(url: Self.source()))
            try contradictory.withContext { context in context.pointee.streams[0]!.pointee.avg_frame_rate = AVRational(num: 23, den: 1) }
            #expect(throws: NativeVideoRendition.Failure.invalidTiming) {
                try NativeVideoRendition.produce(input: contradictory, trackIndex: 0, interval: 0..<2,
                    fragmentIndex: 1, timestampShiftMicroseconds: 83_000)
            }
        }.value
    }

    @Test func cancellationDuringGenerationAndInvalidIntervalsDoNotReturnPartialVideo() async throws {
        try await Task.detached {
            let input = try NativeMediaInput(reader: NativeMediaFileReader(url: Self.source()))
            var checks = 0
            let began = ContinuousClock.now
            #expect(throws: NativeVideoRendition.Failure.cancelled) {
                try NativeVideoRendition.produce(input: input, trackIndex: 0, interval: 0..<2,
                    fragmentIndex: 1, timestampShiftMicroseconds: 83_000, isCancelled: {
                        if checks >= 250 { return true }
                        checks += 1
                        return checks >= 250
                    })
            }
            #expect(checks == 250 && ContinuousClock.now - began < .seconds(10))
            for interval in [-1.0..<2.0, 2.0..<2.0, 0.0..<31.0, 0.0..<Double.infinity] {
                let invalid = try NativeMediaInput(reader: NativeMediaFileReader(url: Self.source()))
                #expect(throws: NativeVideoRendition.Failure.invalidInterval) {
                    try NativeVideoRendition.produce(input: invalid, trackIndex: 0, interval: interval,
                        fragmentIndex: 1, timestampShiftMicroseconds: 83_000)
                }
            }
            print("NATIVE_OPEN_GOP_PHASE stage=mid-generation-cancellation.complete checks=\(checks)")
        }.value
    }

    @Test(arguments: [0.0, 2, 40, 78])
    func convertsActualOpenGOPWithoutDroppingOrReorderingPictures(start: Double) async throws {
        print("NATIVE_OPEN_GOP_PHASE stage=convert.begin start=\(start)")
        let result = try await Task.detached {
            let input = try NativeMediaInput(reader: NativeMediaFileReader(url: Self.source()))
            return try NativeVideoRendition.produce(input: input, trackIndex: 0, interval: start..<min(80.021, start + 2),
                fragmentIndex: Int32(start / 2 + 1), timestampShiftMicroseconds: 83_000)
        }.value
        #expect(result.configuration.width == 1_280 && result.configuration.height == 720)
        #expect(result.configuration.frameRate == .init(numerator: 24, denominator: 1))
        #expect(result.convertedFrames == 48 && result.fragment.timing.sampleCount == 48)
        let url = try Self.root().appendingPathComponent("converted-\(start).mp4")
        try (result.initialization + result.fragment.bytes).write(to: url)
        let pictures = try await Self.decode(url)
        try JSONEncoder().encode(pictures.enumerated().map { Picture(time: $0.element.time, sourceTime: start + Double($0.offset) / 24, hash: $0.element.hash) })
            .write(to: url.deletingPathExtension().appendingPathExtension("pictures.json"))
        #expect(pictures.count == 48)
        print("NATIVE_OPEN_GOP_CONVERTED start=\(start) frames=\(result.convertedFrames) decode=\(result.fragment.timing.decodeTime) duration=\(result.fragment.timing.duration) init=\(result.initialization.count) bytes=\(result.fragment.bytes.count)")
        print("NATIVE_OPEN_GOP_PHASE stage=convert.complete start=\(start)")
    }

    @MainActor @Test func normalPreparerSupportsActualCRAAtMiddleOfMovie() async throws {
        let source = try Self.source()
        let stream = Fixtures.stream(url: source.absoluteString, codec: .h265,
            fileName: source.lastPathComponent, debridService: "local")
        print("NATIVE_OPEN_GOP_PHASE stage=prepare.begin")
        let prepared = try await AVPlayerEngine(resolveStream: { $0 }).prepare(stream: stream, remuxMatroska: true, sourceTime: 44.75,
            makePlayer: silentFixturePlayer)
        let player = try #require(prepared.avPlayer)
        do {
            try await AVPlayerEngine.waitUntilItemReady(player: player, timeout: 18)
            #expect(player.currentItem is NativeMediaVODPlayerItem)
            let item = try #require(player.currentItem as? NativeMediaVODPlayerItem)
            let master = try #require(String(data: try await item.nativeMediaSession.resource(.master), encoding: .utf8))
            #expect(master.contains("hvc1.") && master.contains("RESOLUTION=1280x720"))
            #expect(!master.contains("avc1."), "An open GOP must be copied, not re-encoded while it plays")
            #expect(!master.contains("VIDEO-RANGE=PQ"))
            let audio = try #require(try await item.asset.loadMediaSelectionGroup(for: .audible))
            let captions = try #require(try await item.asset.loadMediaSelectionGroup(for: .legible))
            #expect(audio.options.count == 2 && captions.options.count == 2)
            await AVPlayerEngine.discardPreparedSession(prepared)
            print("NATIVE_OPEN_GOP_PHASE stage=prepare.complete")
        } catch {
            await AVPlayerEngine.discardPreparedSession(prepared)
            throw error
        }
    }

    #if os(visionOS)
    @MainActor @Test func copiedOpenGOPKeepsActualPicturesAcrossSustainedExpansionAndPausedSeeks() async throws {
        let source = try Self.source()
        print("NATIVE_OPEN_GOP_PHASE stage=mounted.prepare")
        let stream = Fixtures.stream(url: source.absoluteString, codec: .h265,
            fileName: source.lastPathComponent, debridService: "local")
        let prepared = try await AVPlayerEngine(resolveStream: { $0 }).prepare(stream: stream, remuxMatroska: true, sourceTime: 3,
            makePlayer: silentFixturePlayer)
        let player = try #require(prepared.avPlayer), item = try #require(player.currentItem as? NativeMediaVODPlayerItem)
        let owner = item.nativeMediaSession
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange])
        item.add(output); player.isMuted = true
        var host: VODNativePresentationHost?
        do {
            player.setMediaSelectionCriteria(AVPlayerMediaSelectionCriteria(preferredLanguages: ["en"], preferredMediaCharacteristics: nil), forMediaCharacteristic: .audible)
            player.setMediaSelectionCriteria(AVPlayerMediaSelectionCriteria(preferredLanguages: ["en"], preferredMediaCharacteristics: nil), forMediaCharacteristic: .legible)
            try await AVPlayerEngine.waitUntilItemReady(player: player, timeout: 18)
            let captions = try #require(try await item.asset.loadMediaSelectionGroup(for: .legible))
            let english = try #require(captions.options.first { $0.extendedLanguageTag == "en" })
            item.select(english, in: captions); player.play()
            try await AVPlayerEngine.waitUntilReady(player: player, isMountedSurfaceReady: { true }, timeout: 18, onState: { _, _ in })
            try #require(await AVPlayerSeekRequest(player: player, to: 3).wait() == .completed)
            let presentation = try VODNativePresentationHost(player: player, subtitles: captions, usesAppPresentation: true)
            host = presentation
            try #require(await presentation.expand(player: player))
            let first = player.currentTime().seconds, began = ContinuousClock.now
            print("NATIVE_OPEN_GOP_PHASE stage=mounted.expanded time=\(first)")
            while player.currentTime().seconds - first < 30 || ContinuousClock.now - began < .seconds(30) {
                try #require(ContinuousClock.now - began < .seconds(45), "Copied video must keep progressing through real open-GOP boundaries")
                try await Task.sleep(for: .milliseconds(50))
            }
            print("NATIVE_OPEN_GOP_PHASE stage=mounted.sustained start=\(first) time=\(player.currentTime().seconds)")
            player.pause()
            var records: [Picture] = []
            for target in [44.75, 2.875, 78.5] {
                let sequence = Int(target / 2)
                let initialization = try await owner.resource(.initialization(track: 0))
                // Leading pictures of a CRA decode only after the segment
                // before it, exactly as they do in continuous playback.
                let opening = max(0, sequence - 1)
                var bytes = initialization
                for index in opening...min(39, sequence + 1) { bytes += try await owner.resource(.segment(track: 0, sequence: index)) }
                let url = try Self.root().appendingPathComponent("served-\(sequence).mp4")
                try bytes.write(to: url)
                let reference = try await Self.decode(url)
                let origin = try #require(reference.first?.time)
                try #require(zip(reference, reference.dropFirst()).allSatisfy { abs($1.time - $0.time - 1.0 / 24) < 0.002 },
                             "No picture may be missing where segments meet")
                // A cold CRA can't show the pictures that precede it, so the
                // first decoded picture is the access point itself.
                let lookup = Dictionary(uniqueKeysWithValues: reference.map { ($0.hash, Double(opening * 2) + $0.time - origin) })
                try #require(await AVPlayerSeekRequest(player: player, to: target, refreshesPausedRendering: true).wait() == .completed)
                let picture = try await Self.picture(player: player, output: output)
                let actual = try #require(lookup[picture.hash], "The paused picture must belong to the served movie, not a stale frame")
                #expect(abs(actual - target) < 1.0 / 24 + 0.002)
                #expect(abs(player.currentTime().seconds - target) < 0.002 && player.rate == 0)
                #expect(item.currentMediaSelection.selectedMediaOption(in: captions) == english)
                records.append(Picture(time: picture.time, sourceTime: actual, hash: picture.hash))
                print("NATIVE_OPEN_GOP_PAUSED target=\(target) picture=\(actual) item=\(player.currentTime().seconds) rate=\(player.rate)")
                if target == 44.75 {
                    print("NATIVE_OPEN_GOP_PHASE stage=paused.hold")
                    try await Task.sleep(for: .seconds(14))
                }
            }
            await presentation.collapse()
            #expect(!presentation.isExpanded)
            #expect(player.rate == 0 && abs(player.currentTime().seconds - 78.5) < 0.002)
            print("NATIVE_OPEN_GOP_PHASE stage=returned.hold")
            try await Task.sleep(for: .seconds(12))
            try JSONEncoder().encode(records).write(to: Self.root().appendingPathComponent("mounted-seeks.json"))
            await presentation.close(); host = nil
            item.remove(output); await AVPlayerEngine.discardPreparedSession(prepared)
            #expect(owner.snapshot.stopped && owner.snapshot.activeJobs == 0 && owner.snapshot.cacheBytes == 0)
            print("NATIVE_OPEN_GOP_PHASE stage=mounted.complete")
        } catch {
            owner.stop()
            if let host { await host.close() }
            item.remove(output); await AVPlayerEngine.discardPreparedSession(prepared); await owner.shutdown()
            throw error
        }
    }
    #endif

    @MainActor private static func picture(player: AVPlayer, output: AVPlayerItemVideoOutput) async throws -> (time: Double, hash: String) {
        let deadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < deadline {
            var display = CMTime.invalid
            if let buffer = output.copyPixelBuffer(forItemTime: player.currentTime(), itemTimeForDisplay: &display) {
                return (display.seconds, try lumaHash(buffer))
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw OpenGOPPictureFailure.unavailable
    }

    @Test(arguments: [-1.0, 0, 2, 4, 40, 78])
    func actualNativePicturesMatchIndependentWholeAndColdSource(start: Double) async throws {
        print("NATIVE_OPEN_GOP_PHASE stage=mux.begin start=\(start)")
        let fixture = try await Task.detached { try Self.produce(start: start) }.value
        let expected = try Self.reference()
        let lookup = Dictionary(uniqueKeysWithValues: expected.frames.map { ($0.lumaSHA256, $0.time) })
        print("NATIVE_OPEN_GOP_PHASE stage=decode.begin start=\(start)")
        let frames = try await Self.decode(fixture.url)
        let originals = try frames.map { try #require(lookup[$0.hash], "Native decoder must return an actual independently decoded source picture") }
        #expect(originals == originals.sorted() && Set(originals).count == originals.count)
        if start < 0 {
            #expect(originals == expected.frames.map(\.time))
        } else {
            let wanted = expected.frames.filter { $0.time >= start && $0.time < min(80, start + 2) }.map(\.time)
            #expect(originals.filter { $0 >= start && $0 < min(80, start + 2) } == wanted)
            #expect(originals.first.map { $0 >= start } == true)
        }
        let records = zip(frames, originals).map { Picture(time: $0.0.time, sourceTime: $0.1, hash: $0.0.hash) }
        try JSONEncoder().encode(records).write(to: fixture.url.deletingPathExtension().appendingPathExtension("pictures.json"))
        print("NATIVE_OPEN_GOP_PICTURES start=\(start) count=\(frames.count) firstSource=\(originals.first ?? -1) lastSource=\(originals.last ?? -1) nativeFirst=\(frames.first?.time ?? -1)")
        print("NATIVE_OPEN_GOP_PHASE stage=decode.complete start=\(start)")
    }

    private struct Reference: Decodable { let frames: [Frame] }
    private struct Frame: Decodable { let time: Double; let lumaSHA256: String }
    private struct Picture: Codable { let time: Double; let sourceTime: Double; let hash: String }
    private struct FragmentRecord: Codable {
        let sequence: Int; let access: String; let decode: Double; let duration: Double
        let sourceStart: Int64; let shift: Int64; let samples: Int
    }

    private static func source() throws -> URL {
        try #require(Bundle(for: OpenGOPBundleMarker.self).url(forResource: "NativeMediaOpenGOPHEVCClock", withExtension: "mkv"))
    }

    private static func reference() throws -> Reference {
        let url = try #require(Bundle(for: OpenGOPBundleMarker.self).url(forResource: "NativeMediaOpenGOPHEVCClock.expected", withExtension: "json"))
        return try JSONDecoder().decode(Reference.self, from: Data(contentsOf: url))
    }

    private static func produce(start: Double) throws -> (url: URL, records: [FragmentRecord]) {
        let reader = try NativeMediaFileReader(url: source())
        let input = try NativeMediaInput(reader: reader)
        let producer = try NativeMediaRemuxProducer(input: input, seekingToSourceTime: max(0, start))
        var manifest: NativeMediaRemuxProducer.Manifest?, header: Data?, bytes = Data(), records: [FragmentRecord] = []
        try producer.runWhile { event in
            switch event {
            case .manifest(let value): manifest = value
            case .initialization(let value) where value.trackIndex == 0: header = value.bytes
            case .fragment(let value) where value.trackIndex == 0:
                let info = try #require(manifest)
                try #require(value.bytes.count <= 48 * 1_024 * 1_024 - bytes.count)
                let base = Double(value.timeBase.numerator) / Double(value.timeBase.denominator)
                records.append(FragmentRecord(sequence: value.sequence, access: String(describing: value.videoAccessPoint),
                    decode: Double(value.timing.decodeTime) * base, duration: Double(value.timing.duration) * base,
                    sourceStart: info.trackDecodeStarts[0]!, shift: info.timestampShiftMicroseconds, samples: Int(value.timing.sampleCount)))
                bytes.append(value.bytes)
            default: break
            }
            return start < 0 || records.count < 2
        }
        let url = try root().appendingPathComponent("start-\(start).mp4")
        try (try #require(header) + bytes).write(to: url)
        try JSONEncoder().encode(records).write(to: url.deletingPathExtension().appendingPathExtension("fragments.json"))
        for record in records { print("NATIVE_OPEN_GOP_FRAGMENT start=\(start) sequence=\(record.sequence) access=\(record.access) decode=\(record.decode) duration=\(record.duration) originalDTS=\(record.sourceStart) shift=\(record.shift) samples=\(record.samples)") }
        return (url, records)
    }

    private static func root() throws -> URL {
        let root = try #require(FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first).appendingPathComponent("NativeOpenGOPQA", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private static func decode(_ url: URL) async throws -> [(time: Double, hash: String)] {
        let asset = AVURLAsset(url: url)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        return try await Task.detached {
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange])
            reader.add(output); try #require(reader.startReading())
            defer { reader.cancelReading() }
            var result: [(Double, String)] = []
            while let sample = output.copyNextSampleBuffer() {
                try #require(result.count < 2_000)
                let picture = try #require(CMSampleBufferGetImageBuffer(sample))
                try #require(CVPixelBufferGetWidth(picture) == 1_280 && CVPixelBufferGetHeight(picture) == 720)
                result.append((CMSampleBufferGetPresentationTimeStamp(sample).seconds, try lumaHash(picture)))
            }
            try #require(reader.status == .completed, "Actual native decode failed: \(String(describing: reader.error))")
            return result
        }.value
    }

    private static func lumaHash(_ picture: CVPixelBuffer) throws -> String {
        try #require(CVPixelBufferGetPixelFormatType(picture) == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        try #require(CVPixelBufferGetWidth(picture) == 1_280 && CVPixelBufferGetHeight(picture) == 720)
        CVPixelBufferLockBaseAddress(picture, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(picture, .readOnly) }
        let row = CVPixelBufferGetBytesPerRowOfPlane(picture, 0)
        let base = try #require(CVPixelBufferGetBaseAddressOfPlane(picture, 0))
        var hash = SHA256()
        for y in 0..<720 { hash.update(data: Data(bytes: base.advanced(by: y * row), count: 1_280)) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

private final class OpenGOPBundleMarker: NSObject {}
private enum OpenGOPPictureFailure: Error { case unavailable }
