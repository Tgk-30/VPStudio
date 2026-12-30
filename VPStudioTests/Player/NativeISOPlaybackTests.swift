import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import Libavcodec
import Libavformat
import Libavutil
import Testing
@testable import VPStudio

@Suite("ISO native movie publication", .serialized)
struct NativeISOPlaybackTests {
    @Test func joinsPersistentIDsRatherThanAssumingOrdinalPlusOne() async throws {
        let (_, catalog) = try await fixture()
        try await Task.detached {
            let ids: [Int32] = [5, 1, 2, 4, 3]
            let index = try NativeISOPlaybackIndex(catalog: catalog, streams: ids.enumerated().map {
                .init(index: Int32($0.offset), persistentID: $0.element)
            })
            #expect(index.tracks[0]?.id == 5 && index.tracks[1]?.id == 1)
            #expect(index.timedText[0]?.sourceTrackID == 5 && index.timedText[3]?.sourceTrackID == 4)
            for ids: [Int32] in [[1, 1, 3, 4, 5], [1, 2, 3, 4, 99], [1, 2, 3, 4]] {
                #expect(throws: NativeISOPlaybackIndex.Failure.invalidInventory) {
                    try NativeISOPlaybackIndex(catalog: catalog, streams: ids.enumerated().map {
                        .init(index: Int32($0.offset), persistentID: $0.element)
                    })
                }
            }
        }.value
    }

    @Test func cadenceUsesDecodeDeltasNotUnreliableCursorDurations() async throws {
        let (_, original) = try await fixture()
        try await Task.detached {
            let video = try #require(original.tracks.first { $0.id == 1 })
            let samples: [NativeISOSampleCatalog.Sample] = [0, 40, 100].map {
                .init(presentation: $0, decode: $0, cursorDuration: 999, byteOffset: 0,
                      byteCount: 1, formatIndex: 0, syncFlags: 1)
            }
            let duration = CMTime(value: 1, timescale: 1)
            let range = CMTimeRange(start: .zero, duration: duration)
            let track = NativeISOSampleCatalog.Track(id: 47, mediaType: video.mediaType, timeScale: 1_000,
                edits: [.init(source: range, target: range)], formats: video.formats, samples: samples)
            let catalog = NativeISOSampleCatalog(sourceLength: original.sourceLength, duration: duration, tracks: [track])
            let index = try NativeISOPlaybackIndex(catalog: catalog, streams: [.init(index: 0, persistentID: 47)])
            #expect(try index.maximumFrameRate(track: 0) == 25)
            #expect(try index.videoBoundaries(track: 0) == [0, 0.04, 0.1, 1])
        }.value
    }

    @Test func quantizedPictureTimesSurviveInsteadOfBeingForcedOntoAnAverageRate() async throws {
        let (url, catalog) = try await fixture()
        try await Task.detached {
            let index = try playbackIndex(url, catalog)
            let first = try index.videoTimeline(track: 0, interval: 0..<1).pictures
            let second = try index.videoTimeline(track: 0, interval: 1..<index.duration).pictures
            #expect(first.count == 24 && second.count == 24)
            #expect(first.first?.presentation == 0 && second.first?.presentation == 90_000)
            #expect(Set(first.map(\.duration)).count > 1)
            #expect(first.last.map { $0.presentation + $0.duration } == 90_000)
            #expect(second.last.map { $0.presentation + $0.duration } == 179_910)
            // Preserve the authored audio tail; do not invent a tolerance to
            // equate the asset's 1.999s picture end with the 2.000167s movie.
            #expect(index.duration > CMTimeGetSeconds(catalog.duration))
        }.value
    }

    @Test func aConversionTimelineCannotSilentlySkipDuplicateOrOverflowPictures() {
        typealias Picture = NativeVideoRendition.PictureTiming
        let cases: [[Picture]] = [[], [.init(presentation: -1, duration: 1)],
            [.init(presentation: 0, duration: 0)], [.init(presentation: Int64.max, duration: 1)],
            [.init(presentation: 0, duration: 2), .init(presentation: 3, duration: 1)],
            [.init(presentation: 0, duration: 2), .init(presentation: 0, duration: 1)]]
        for pictures in cases {
            #expect(throws: NativeVideoRendition.Failure.invalidTiming) { try NativeVideoRendition.Timeline(pictures: pictures) }
        }
    }

    @Test func whollyUnspecifiedColourIsNotRelabelledAs709OrMixedWithHDR() {
        var source = AVCodecParameters()
        source.codec_type = AVMEDIA_TYPE_VIDEO; source.codec_id = AV_CODEC_ID_HEVC
        source.profile = FF_PROFILE_HEVC_MAIN; source.width = 64; source.height = 48
        source.format = AV_PIX_FMT_YUV420P.rawValue; source.color_range = AVCOL_RANGE_MPEG
        source.color_trc = AVCOL_TRC_UNSPECIFIED; source.color_primaries = AVCOL_PRI_UNSPECIFIED; source.color_space = AVCOL_SPC_UNSPECIFIED
        #expect(NativeVideoRendition.supports(source))
        for transfer in [AVCOL_TRC_BT709, AVCOL_TRC_SMPTE2084, AVCOL_TRC_ARIB_STD_B67] {
            var changed = source; changed.color_trc = transfer
            #expect(!NativeVideoRendition.supports(changed))
        }
    }

    @Test func encodedTextRequiresEveryCorrectExternalOwnerBeforePublication() async throws {
        let (url, catalog) = try await fixture()
        try await Task.detached {
            let index = try playbackIndex(url, catalog)
            let inventories: [[Int32: NativeISOSubtitleTrack]] = [[:], [3: try #require(index.timedText[3])]]
            for owners in inventories {
                let producer = try NativeMediaRemuxProducer(input: input(url), indexedTimedTextTracks: owners)
                #expect(throws: NativeMediaRemuxProducer.Failure.unsupportedTracks) {
                    try producer.run { _ in Issue.record("Incomplete text inventory escaped") }
                }
            }
            let wrong = try NativeISOSubtitleTrack(catalog: catalog, trackID: 5, nativeTrackIndex: 3)
            let producer = try NativeMediaRemuxProducer(input: input(url),
                indexedTimedTextTracks: [3: wrong, 4: try #require(index.timedText[4])])
            #expect(throws: NativeMediaRemuxProducer.Failure.unsupportedTracks) {
                try producer.run { _ in Issue.record("Incorrect persistent text ID escaped") }
            }
        }.value
    }

    @Test func allCopiedAVPacketsSurviveAndTextKeepsItsActualCodecIdentity() async throws {
        let (url, catalog) = try await fixture()
        try await Task.detached {
            let index = try playbackIndex(url, catalog)
            let producer = try NativeMediaRemuxProducer(input: input(url), indexedTimedTextTracks: index.timedText)
            var manifest: NativeMediaRemuxProducer.Manifest?, output: [Int32: Data] = [:], textEvents = 0
            try producer.run { event in
                switch event {
                case .manifest(let value): manifest = value
                case .initialization(let value): output[value.trackIndex] = value.bytes
                case .fragment(let value): output[value.trackIndex, default: Data()].append(value.bytes)
                case .subtitle: textEvents += 1
                case .completed: break
                }
            }
            #expect(try #require(manifest).tracks.map(\.codec) == [.hevc, .aac, .aac, .tx3g, .tx3g])
            let description = try #require(manifest)
            print("ISO_BOOTSTRAP duration=\(String(describing: description.sourceDuration)) indexed=\(index.duration) precision=\(index.precision) anchor=\(description.decodeAnchorSourceTime) starts=\(description.trackDecodeStarts) boundaries=\(try index.videoBoundaries(track: 0))")
            for track in catalog.tracks {
                print("ISO_AUTHORED_END id=\(track.id) ends=\(track.edits.map { CMTimeGetSeconds(CMTimeRangeGetEnd($0.target)) })")
            }
            #expect(textEvents == 0 && output.count == 3)
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("ISO-packet-check-\(UUID())")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }
            let original = try packets(url)
            for (track, bytes) in output {
                let path = root.appendingPathComponent("\(track).mp4")
                try bytes.write(to: path)
                #expect(try packets(path)[0] == original[track])
            }
        }.value
    }

    @Test func actualVODSessionPublishesAVAndIndependentLanguageResourcesThenDrains() async throws {
        let (url, catalog) = try await fixture()
        let pin = NativeMediaFileReader.RepresentationPin()
        let session = try NativeMediaVODSession(container: .isoBaseMedia) { _ in
            try NativeMediaFileReader(url: url, representationPin: pin)
        }
        do {
            let endpoint = try await session.start(preparingSourceTime: 0.5)
            #expect(endpoint.host == "127.0.0.1")
            let (master, response) = try await URLSession.shared.data(from: endpoint)
            #expect((response as? HTTPURLResponse)?.statusCode == 200)
            let text = String(decoding: master, as: UTF8.self)
            #expect(text.contains("TYPE=SUBTITLES") && text.contains("LANGUAGE=\"en\"") && text.contains("LANGUAGE=\"fr\""))
            let first = try await session.resource(.subtitle(track: 3, sequence: 0))
            let french = try await session.resource(.subtitle(track: 4, sequence: 0))
            #expect(String(decoding: first, as: UTF8.self).contains("Native range English"))
            #expect(String(decoding: french, as: UTF8.self).contains("Native range French"))
            #expect(try await session.resource(.subtitle(track: 3, sequence: 0)) == first)
            #expect(try await session.resource(.initialization(track: 0)).count > 0)
            #expect(try await session.resource(.segment(track: 0, sequence: 1)).count > 0)
            #expect(try await session.resource(.segment(track: 1, sequence: 1)).count > 0)
            #expect(try await session.resource(.subtitle(track: 3, sequence: 1)).count > 0)
            let nativeMovie = try await session.resource(.initialization(track: 0))
                + session.resource(.segment(track: 0, sequence: 0))
                + session.resource(.segment(track: 0, sequence: 1))
            try await compareNativePictures(source: url, catalog: catalog, converted: nativeMovie)
            await session.shutdown()
            #expect(session.snapshot.stopped && session.snapshot.activeJobs == 0 && session.snapshot.cacheBytes == 0)
        } catch {
            print("ISO_SESSION_FAILURE type=\(String(reflecting: type(of: error))) error=\(error)")
            await session.shutdown()
            throw error
        }
    }

    @Test func existingMatroskaColdSeekAndCaptionPublicationStillWork() async throws {
        let url = try #require(Bundle(for: ISOPlaybackBundleMarker.self).url(forResource: "NativeMediaSeekableAVC", withExtension: "mkv"))
        let pin = NativeMediaFileReader.RepresentationPin()
        let session = try NativeMediaVODSession { _ in try NativeMediaFileReader(url: url, representationPin: pin) }
        do {
            _ = try await session.start(preparingSourceTime: 6.5)
            #expect(try await session.resource(.segment(track: 0, sequence: 6)).count > 0)
            let english = try await session.resource(.subtitle(track: 3, sequence: 6))
            let french = try await session.resource(.subtitle(track: 4, sequence: 6))
            #expect(String(decoding: english, as: UTF8.self).contains("00:00:04.183 --> 00:00:07.883\nNative English cue 2"))
            #expect(String(decoding: french, as: UTF8.self).contains("00:00:04.183 --> 00:00:07.883\nNative French cue 2"))
            await session.shutdown()
            #expect(session.snapshot.stopped && session.snapshot.activeJobs == 0)
        } catch { await session.shutdown(); throw error }
    }

    @Test func cancellingMetadataPreparationRevokesTheSameOwnerAndConcurrentStartIsRejected() async throws {
        let (url, _) = try await fixture()
        let blocked = try ISOBlockedMetadataReader(url)
        let session = try NativeMediaVODSession(container: .isoBaseMedia,
            metadataReaderFactory: { _ in blocked }, readerFactory: { _ in try NativeMediaFileReader(url: url) })
        let first = Task { try await session.start() }
        do {
            let deadline = ContinuousClock.now + .seconds(2)
            while !blocked.started && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
            try #require(blocked.started)
            do {
                _ = try await session.start()
                Issue.record("A second preparation must not replace the first owner")
            } catch let error as NativeMediaVODSession.Failure { #expect(error == .busy) }
            session.stop()
            await session.shutdown()
            if case .success = await first.result { Issue.record("A cancelled owner published a URL") }
            #expect(blocked.cancelCalls == 1)
            #expect(session.snapshot.stopped && session.snapshot.activeJobs == 0 && session.snapshot.cacheBytes == 0)
        } catch { session.stop(); await session.shutdown(); _ = await first.result; throw error }
    }

    private func fixture() async throws -> (URL, NativeISOSampleCatalog) {
        let url = try #require(Bundle(for: ISOPlaybackBundleMarker.self).url(forResource: "NativeMediaRange", withExtension: "mp4"))
        let source = try NativeISOAssetSource(reader: NativeMediaFileReader(url: url))
        return (url, try await source.readCatalog())
    }
}

private struct ISODecodedPicture: Sendable { let time: Double; let width: Int; let height: Int; let bytes: Data }

private func compareNativePictures(source: URL, catalog: NativeISOSampleCatalog, converted: Data) async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("ISO-native-decode-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let path = root.appendingPathComponent("converted.mp4")
    try converted.write(to: path)
    // The fixture's original hev1 entry is not accepted by AVAssetReader here.
    // Decode the packet-identical hvc1 reference, not a re-encoded substitute.
    // The separate full-inventory test verifies every copied packet's bytes.
    let reference = root.appendingPathComponent("packet-identical-hvc1.mp4")
    let copied = try await Task.detached {
        let index = try playbackIndex(source, catalog)
        let producer = try NativeMediaRemuxProducer(input: input(source), indexedTimedTextTracks: index.timedText)
        var bytes = Data()
        try producer.run { event in
            switch event {
            case .initialization(let value) where value.trackIndex == 0: bytes.append(value.bytes)
            case .fragment(let value) where value.trackIndex == 0: bytes.append(value.bytes)
            default: break
            }
        }
        return bytes
    }.value
    try copied.write(to: reference)
    let original = try await decodePictures(reference), output = try await decodePictures(path)
    try #require(original.count == 48 && output.count == original.count)
    // Fragmented HEVC native reading can retime the copied reference at its
    // open-GOP boundary. Check conversion clocks against original coded PTS,
    // independently demuxed in display order, not that decoder's retiming.
    let authored = try await Task.detached { try presentationTimes(source) }.value
    try #require(authored.count == output.count)
    let shift = output[0].time - authored[0]
    var error: Int64 = 0, bytes = 0
    for (offset, pair) in zip(original, output).enumerated() {
        let (before, after) = pair
        try #require(before.width == after.width && before.height == after.height && before.bytes.count == after.bytes.count)
        // Copied fragments keep the source's millisecond packet clock.
        #expect(abs(after.time - authored[offset] - shift) <= 0.001)
        error += zip(before.bytes, after.bytes).reduce(Int64(0)) { $0 + Int64(abs(Int($1.0) - Int($1.1))) }
        bytes += before.bytes.count
    }
    let average = Double(error) / Double(bytes)
    #expect(average < 8, "The actual decoded fixture must retain its picture, not only its frame count")
    print("ISO_NATIVE_DECODE frames=\(output.count) width=\(output[0].width) height=\(output[0].height) relativeClockTolerance=\(1.5 / 90_000) meanAbsoluteBGRAError=\(average)")
}

private func presentationTimes(_ url: URL) throws -> [Double] {
    let source = try input(url)
    defer { source.cancel() }
    return try source.withContext { context in
        var times: [Double] = [], allocated = av_packet_alloc()
        defer { av_packet_free(&allocated) }
        let packet = try #require(allocated), base = context.pointee.streams[0]!.pointee.time_base
        while true {
            let status = av_read_frame(context, packet)
            if status == -541_478_725 { break }
            try #require(status >= 0)
            defer { av_packet_unref(packet) }
            if packet.pointee.stream_index == 0 { times.append(Double(packet.pointee.pts) * Double(base.num) / Double(base.den)) }
        }
        return times.sorted()
    }
}

private func decodePictures(_ url: URL) async throws -> [ISODecodedPicture] {
    let asset = AVURLAsset(url: url)
    let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
    return try await Task.detached {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        reader.add(output)
        try #require(reader.startReading(), "Native decoder failed for \(url.lastPathComponent): \(String(describing: reader.error))")
        var frames: [ISODecodedPicture] = []
        while let sample = output.copyNextSampleBuffer() {
            let buffer = try #require(CMSampleBufferGetImageBuffer(sample))
            CVPixelBufferLockBaseAddress(buffer, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
            let base = try #require(CVPixelBufferGetBaseAddress(buffer)), stride = CVPixelBufferGetBytesPerRow(buffer)
            var bytes = Data()
            for row in 0..<height { bytes.append(Data(bytes: base.advanced(by: row * stride), count: width * 4)) }
            frames.append(.init(time: CMSampleBufferGetPresentationTimeStamp(sample).seconds, width: width, height: height, bytes: bytes))
        }
        #expect(reader.status == .completed)
        return frames
    }.value
}

private func input(_ url: URL) throws -> NativeMediaInput {
    try NativeMediaInput(reader: NativeMediaFileReader(url: url), container: .isoBaseMedia)
}

private func playbackIndex(_ url: URL, _ catalog: NativeISOSampleCatalog) throws -> NativeISOPlaybackIndex {
    let source = try input(url)
    defer { source.cancel() }
    return try source.withContext { context in
        try NativeISOPlaybackIndex(catalog: catalog, streams: (0..<Int(context.pointee.nb_streams)).map {
            let stream = context.pointee.streams[$0]!
            return .init(index: stream.pointee.index, persistentID: stream.pointee.id)
        })
    }
}

private func packets(_ url: URL) throws -> [Int32: [Data]] {
    let source = try input(url)
    defer { source.cancel() }
    return try source.withContext { context in
        var result: [Int32: [Data]] = [:], allocated = av_packet_alloc()
        defer { av_packet_free(&allocated) }
        let packet = try #require(allocated)
        while true {
            let status = av_read_frame(context, packet)
            if status == -541_478_725 { break }
            try #require(status >= 0)
            defer { av_packet_unref(packet) }
            if let bytes = packet.pointee.data {
                result[packet.pointee.stream_index, default: []].append(Data(bytes: bytes, count: Int(packet.pointee.size)))
            }
        }
        return result
    }
}

private final class ISOPlaybackBundleMarker: NSObject {}

private final class ISOBlockedMetadataReader: NativeMediaByteReader, @unchecked Sendable {
    private let base: NativeMediaFileReader
    private let condition = NSCondition()
    private var reading = false, cancelled = false, cancellations = 0
    var started: Bool { condition.lock(); defer { condition.unlock() }; return reading }
    var cancelCalls: Int { condition.lock(); defer { condition.unlock() }; return cancellations }
    init(_ url: URL) throws { base = try NativeMediaFileReader(url: url) }
    func size() throws -> Int64 { try base.size() }
    func seek(to offset: Int64, relativeTo origin: Int32) throws -> Int64 { try base.seek(to: offset, relativeTo: origin) }
    func read(into buffer: UnsafeMutablePointer<UInt8>, count: Int) throws -> Int {
        condition.lock(); defer { condition.unlock() }
        reading = true
        while !cancelled { condition.wait() }
        throw CancellationError()
    }
    func cancel() {
        condition.lock(); cancellations += 1; cancelled = true; condition.broadcast(); condition.unlock()
        base.cancel()
    }
}
