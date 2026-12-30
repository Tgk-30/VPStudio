import Foundation
import AVFoundation
import CoreMedia
import CoreVideo
import CryptoKit
import Libavcodec
import Libavformat
import Libavutil
import Testing
@testable import VPStudio

@Suite("Incremental native remux production", .serialized)
struct NativeMediaRemuxProducerTests {
    typealias Producer = NativeMediaRemuxProducer

    @Test func anExternalAudioOwnerCannotSilentlyExcludeVideoNativeAudioOrUnknownTracks() async throws {
        try await worker { () throws -> Void in
            for index: Int32 in [0, 1, 99] {
                let fixture = try RemuxFixture()
                defer { fixture.server.stop() }
                let producer = try Producer(input: fixture.input, convertedAudioTrackIndices: [index])
                #expect(throws: Producer.Failure.unsupportedTracks) { try producer.run { _ in Issue.record("Invalid inventory was published") } }
            }
        }
    }

    @Test func realHTTPProducesNativeFragmentsBeforeTheSourceIsDownloadedAndPreservesEveryTrack() async throws {
        let decode = try await worker { () throws -> FirstNativeFragment in
            let fixture = try RemuxFixture()
            defer { fixture.server.stop() }
            let producer = try Producer(input: fixture.input)
            var manifest: Producer.Manifest?, completion: Producer.Completion?
            var media: [Int32: Data] = [:], clocks: [Int32: Producer.TimeBase] = [:]
            var samples: [Int32: Int] = [:], captions: [Int32: [Producer.SubtitleCue]] = [:]
            var firstVideo: Data?, firstOutputReadBytes: Int?, firstOutputPacketCount: Int?
            var accessPoints: [NativeVideoAccessPoint] = []
            try producer.run { event in
                switch event {
                case .manifest(let value): manifest = value
                case .initialization(let value): media[value.trackIndex] = value.bytes; clocks[value.trackIndex] = value.timeBase
                case .fragment(let value):
                    if value.trackIndex == 0 { accessPoints.append(try #require(value.videoAccessPoint)) }
                    else { #expect(value.videoAccessPoint == nil) }
                    if firstOutputReadBytes == nil {
                        firstOutputReadBytes = fixture.server.responseBodyByteCount
                        firstOutputPacketCount = value.sourcePacketsRead
                    }
                    media[value.trackIndex, default: Data()].append(value.bytes)
                    samples[value.trackIndex, default: 0] += value.timing.sampleCount
                    if value.trackIndex == 0, firstVideo == nil { firstVideo = media[0] }
                case .subtitle(let cue): captions[cue.trackIndex, default: []].append(cue)
                case .completed(let value): completion = value
                }
            }
            #expect(producer.status == .completed)
            #expect(throws: Producer.Failure.alreadyStarted) { try producer.run { _ in } }
            let description = try #require(manifest), finished = try #require(completion)
            #expect(description.sessionID == producer.id)
            #expect(description.requestedSourceTime == 0 && description.decodeAnchorSourceTime == 0)
            #expect(description.tracks.map(\.codec) == [.hevc, .aac, .aac, .subRip, .subRip])
            #expect(description.tracks.map(\.language) == [nil, "eng", "fra", "eng", "fra"])
            #expect(description.sourceDuration.map { $0 >= 12 && $0 < 13 } == true)
            #expect(try #require(firstOutputReadBytes) < fixture.source.count)
            #expect(try #require(firstOutputPacketCount) < 1_422)
            #expect(finished.sourcePacketsRead == 1_422)
            #expect(fixture.server.connectionCount == 1)
            #expect(accessPoints.count == 12)
            #expect(accessPoints.first == .idr)
            #expect(accessPoints.dropFirst().allSatisfy { $0 == .cra })
            print("REMUX_ACCESS_POINTS \(accessPoints.map(\.rawValue).joined(separator: ","))")
            print("REMUX_ACCEPT firstFragmentSourceBytes=\(firstOutputReadBytes!) totalSourceBytes=\(fixture.source.count) firstFragmentPacketsRead=\(firstOutputPacketCount!) totalPackets=\(finished.sourcePacketsRead) timestampShiftMicroseconds=\(description.timestampShiftMicroseconds)")
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("NativeRemux-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            do {
                for track in description.tracks {
                    let expected = try #require(fixture.expected[String(track.index)])
                    #expect(finished.trackPacketCounts[track.index] == expected.packetCount)
                    let offset = try #require(description.trackOffsets[track.index])
                    if track.codec == .subRip {
                        let cues = captions[track.index] ?? []
                        #expect(cues.count == expected.packetCount)
                        #expect(Self.sequenceHash(cues.map { Data($0.text.utf8) }) == expected.payloadSequenceSHA256)
                        #expect(cues.map { $0.start - offset } == expected.presentations)
                        #expect(cues.allSatisfy { $0.duration == 3_700 })
                    } else {
                        #expect(samples[track.index] == expected.packetCount)
                        let path = root.appendingPathComponent("track-\(track.index).mp4")
                        try #require(media[track.index]).write(to: path)
                        let observed = try Self.packets(path)
                        #expect(observed.payloads.count == expected.packetCount)
                        #expect(Self.sequenceHash(observed.payloads) == expected.payloadSequenceSHA256)
                        #expect(observed.presentations.count == expected.presentations.count)
                        let base = Double(expected.timeBaseNumerator) / Double(expected.timeBaseDenominator)
                        for (actual, original) in zip(observed.presentations, expected.presentations) {
                            #expect(abs(actual - Double(original + offset) * base) <= base + 0.000_001)
                        }
                        #expect(finished.fragmentCounts[track.index, default: 0] > 1)
                    }
                }
                let first = root.appendingPathComponent("first-video-fragment.mp4")
                try #require(firstVideo).write(to: first)
                let firstPTS = Double(fixture.expected["0"]!.presentations[0] + description.trackOffsets[0]!) / 1_000
                return FirstNativeFragment(root: root, url: first, expectedPresentation: firstPTS)
            } catch {
                try? FileManager.default.removeItem(at: root)
                throw error
            }
        }
        defer { try? FileManager.default.removeItem(at: decode.root) }
        let asset = AVURLAsset(url: decode.url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let track = try #require(tracks.first)
        try await worker { () throws -> Void in
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
            reader.add(output)
            try #require(reader.startReading())
            defer { reader.cancelReading() }
            let sample = try #require(output.copyNextSampleBuffer())
            let picture = try #require(CMSampleBufferGetImageBuffer(sample))
            #expect(CVPixelBufferGetWidth(picture) == 64 && CVPixelBufferGetHeight(picture) == 48)
            #expect(abs(CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sample)) - decode.expectedPresentation) <= 0.001)
            CVPixelBufferLockBaseAddress(picture, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(picture, .readOnly) }
            let address = try #require(CVPixelBufferGetBaseAddress(picture))
            let stride = CVPixelBufferGetBytesPerRow(picture)
            var visible = Data()
            for row in 0..<48 { visible.append(address.advanced(by: row * stride).assumingMemoryBound(to: UInt8.self), count: 64 * 4) }
            #expect(Set(visible).count > 4)
            print("REMUX_NATIVE_FRAME width=64 height=48 pts=\(CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sample))) expected=\(decode.expectedPresentation) visibleByteValues=\(Set(visible).count)")
        }
    }

    @Test(arguments: [0.0, 6.5]) func sinkBackpressureStopsReadAheadAndCancellationEndsTheSameProducer(_ sourceTime: TimeInterval) async throws {
        let control = RemuxBackpressureControl()
        let task = Task {
            try await worker { () throws -> Void in
                let fixture = try RemuxFixture()
                defer { fixture.server.stop() }
                let producer = try Producer(input: fixture.input, seekingToSourceTime: sourceTime)
                control.install(producer: producer, server: fixture.server)
                var held = false
                try producer.run { event in
                    if case .completed = event { control.markCompletion() }
                    if case .fragment = event, !held {
                        held = true
                        control.waiting.signal()
                        guard control.proceed.wait(timeout: .now() + 10) == .success else { throw URLError(.timedOut) }
                    }
                }
            }
        }
        let ready = try await worker { control.waiting.wait(timeout: .now() + 10) == .success }
        defer { control.proceed.signal() }
        guard ready, let state = control.snapshot else {
            control.snapshot?.producer.cancel()
            control.proceed.signal()
            _ = try? await task.value
            Issue.record("Producer did not reach bounded sink backpressure")
            return
        }
        let before = state.server.responseBodyByteCount
        #expect(state.producer.status == .running)
        try await worker {
            Thread.sleep(forTimeInterval: 0.03)
            #expect(state.server.responseBodyByteCount == before)
        }
        state.producer.cancel()
        control.proceed.signal()
        await #expect(throws: Producer.Failure.cancelled) { try await task.value }
        #expect(state.producer.status == .cancelled && !control.didComplete)
        print("REMUX_BACKPRESSURE sourceBytesHeld=\(before) noReadAhead=true cancellation=cancelled completed=false")
    }

    @Test func sourceTimeSeekRetainsTheOriginalEpochEveryRemainingPacketAndSpanningCaptions() async throws {
        for resource in ["NativeMediaProducer", "NativeMediaSeekableAVC"] {
            try await worker { () throws -> Void in
                let fixture = try RemuxFixture(resource: resource)
                defer { fixture.server.stop() }
                let producer = try Producer(input: fixture.input, seekingToSourceTime: 6.5)
                var description: Producer.Manifest?, finished: Producer.Completion?
                var media: [Int32: Data] = [:], captions: [Int32: [Producer.SubtitleCue]] = [:]
                var firstAccess: NativeVideoAccessPoint?
                try producer.run { event in
                    switch event {
                    case .manifest(let value): description = value
                    case .initialization(let value): media[value.trackIndex] = value.bytes
                    case .fragment(let value):
                        media[value.trackIndex, default: Data()].append(value.bytes)
                        if value.trackIndex == 0, firstAccess == nil { firstAccess = value.videoAccessPoint }
                    case .subtitle(let cue): captions[cue.trackIndex, default: []].append(cue)
                    case .completed(let value): finished = value
                    }
                }
                let manifest = try #require(description), completion = try #require(finished)
                #expect(producer.status == .completed)
                #expect(manifest.requestedSourceTime == 6.5)
                #expect(abs(manifest.decodeAnchorSourceTime - 6) <= 0.001)
                #expect(manifest.timestampShiftMicroseconds == 83_000)
                #expect(firstAccess == (resource == "NativeMediaProducer" ? .cra : .idr))
                let root = FileManager.default.temporaryDirectory.appendingPathComponent("NativeRemuxSeek-\(UUID().uuidString)", isDirectory: true)
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: root) }
                let source = try #require(Bundle(for: RemuxBundleMarker.self).url(forResource: resource, withExtension: "mkv"))
                for track in manifest.tracks {
                    let offset = try #require(manifest.trackOffsets[track.index])
                    let offsetSeconds = Double(offset) * Double(track.timeBase.numerator) / Double(track.timeBase.denominator)
                    if track.codec == .subRip {
                        let cues = captions[track.index] ?? []
                        let language = track.index == 3 ? "English" : "French"
                        #expect(cues.map(\.text) == ["Native \(language) cue 2", "Native \(language) cue 3"])
                        #expect(cues.map { Double($0.start) * Double($0.timeBase.numerator) / Double($0.timeBase.denominator) } == [4.183, 8.183])
                        #expect(cues.allSatisfy { abs(Double($0.duration) * Double($0.timeBase.numerator) / Double($0.timeBase.denominator) - 3.7) < 0.000_001 })
                    } else {
                        let path = root.appendingPathComponent("track-\(track.index).mp4")
                        try #require(media[track.index]).write(to: path)
                        let actual = try Self.packets(path), original = try Self.packets(source, trackIndex: track.index)
                        let first = try #require(actual.presentations.first)
                        let suffix = try #require(original.presentations.firstIndex { abs($0 + offsetSeconds - first) <= 0.001 })
                        #expect(suffix > 0)
                        #expect(actual.payloads.count == original.payloads.count - suffix)
                        #expect(completion.trackPacketCounts[track.index] == actual.payloads.count)
                        #expect(Self.sequenceHash(actual.payloads) == Self.sequenceHash(Array(original.payloads[suffix...])))
                        for (observed, authored) in zip(actual.presentations, original.presentations[suffix...]) {
                            #expect(abs(observed - authored - offsetSeconds) <= 0.001_001)
                        }
                    }
                }
                print("REMUX_SEEK resource=\(resource) requested=6.5 anchor=\(manifest.decodeAnchorSourceTime) shift=\(manifest.timestampShiftMicroseconds) firstAccess=\(firstAccess!.rawValue) captions=English2,English3,French2,French3 packetSuffixesPreserved=true")
            }
        }
    }

    @Test func soughtClosedGOPFirstFragmentDecodesTheSourcePictureWithAnExplicitAssetClockOrigin() async throws {
        let decode = try await worker { () throws -> FirstNativeFragment in
            let fixture = try RemuxFixture(resource: "NativeMediaSeekableAVC")
            defer { fixture.server.stop() }
            let producer = try Producer(input: fixture.input, seekingToSourceTime: 6.5)
            var first = Data(), description: Producer.Manifest?, decodeOrigin: Double?, captured = false
            try producer.run { event in
                if case .manifest(let value) = event { description = value }
                if case .initialization(let value) = event, value.trackIndex == 0 { first = value.bytes }
                if case .fragment(let value) = event, value.trackIndex == 0, !captured {
                    #expect(value.videoAccessPoint == .idr)
                    decodeOrigin = Double(value.timing.decodeTime) * Double(value.timeBase.numerator) / Double(value.timeBase.denominator)
                    first.append(value.bytes); captured = true
                }
            }
            let manifest = try #require(description)
            let origin = try #require(decodeOrigin)
            let video = try #require(manifest.tracks.first { $0.index == 0 })
            let sourceDTS = try #require(manifest.trackDecodeStarts[0]), shift = try #require(manifest.trackOffsets[0])
            #expect(abs(origin - Double(sourceDTS + shift) * Double(video.timeBase.numerator) / Double(video.timeBase.denominator)) <= 0.001)
            try #require(captured)
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("NativeSoughtFrame-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let path = root.appendingPathComponent("first.mp4")
            try first.write(to: path)
            return FirstNativeFragment(root: root, url: path,
                expectedPresentation: manifest.decodeAnchorSourceTime + Double(manifest.timestampShiftMicroseconds) / 1_000_000,
                nativeAssetDecodeOrigin: origin)
        }
        defer { try? FileManager.default.removeItem(at: decode.root) }
        let asset = AVURLAsset(url: decode.url)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        try await worker { () throws -> Void in
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
            reader.add(output)
            try #require(reader.startReading())
            defer { reader.cancelReading() }
            let sample = try #require(output.copyNextSampleBuffer())
            let picture = try #require(CMSampleBufferGetImageBuffer(sample))
            #expect(CVPixelBufferGetWidth(picture) == 64 && CVPixelBufferGetHeight(picture) == 48)
            let pts = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sample))
            #expect(abs(pts + decode.nativeAssetDecodeOrigin - decode.expectedPresentation) <= 0.001)
            #expect(abs(pts - 0.083) <= 0.001 && abs(decode.nativeAssetDecodeOrigin - 6) <= 0.001)
            CVPixelBufferLockBaseAddress(picture, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(picture, .readOnly) }
            let bytes = try #require(CVPixelBufferGetBaseAddress(picture)).assumingMemoryBound(to: UInt8.self)
            var visible = Set<UInt8>()
            for row in 0..<48 {
                for column in 0..<(64 * 4) { visible.insert(bytes[row * CVPixelBufferGetBytesPerRow(picture) + column]) }
            }
            #expect(visible.count > 4)
            print("REMUX_SEEK_NATIVE_FRAME width=64 height=48 assetPTS=\(pts) explicitDecodeOrigin=\(decode.nativeAssetDecodeOrigin) codedPTS=\(pts + decode.nativeAssetDecodeOrigin) expectedCodedPTS=\(decode.expectedPresentation) visibleByteValues=\(visible.count) playerTimelineAcceptance=false")
        }
    }

    @Test func invalidSeekRequestsCannotPublishAnOptimisticManifest() async throws {
        try await worker { () throws -> Void in
            let fixture = try RemuxFixture()
            defer { fixture.server.stop() }
            for time in [-1, Double.nan, .infinity, Double.greatestFiniteMagnitude] {
                #expect(throws: Producer.Failure.invalidSeek) { try Producer(input: fixture.input, seekingToSourceTime: time) }
            }
            let producer = try Producer(input: fixture.input, seekingToSourceTime: 20)
            #expect(throws: Producer.Failure.invalidSeek) { try producer.run { _ in Issue.record("Invalid seek emitted output") } }
            #expect(producer.status == .failed)
        }
    }

    @Test func seekPrerollKeepsCaptionGapsAndExclusiveEndsOnTheOriginalClock() async throws {
        for (time, active) in [(0.5, 1), (3.8, 0), (4.2, 2), (7.9, 0), (8.2, 3), (11.9, 0)] {
            try await worker { () throws -> Void in
                let fixture = try RemuxFixture()
                defer { fixture.server.stop() }
                let producer = try Producer(input: fixture.input, seekingToSourceTime: time)
                var description: Producer.Manifest?, captions: [Producer.SubtitleCue] = []
                try producer.run { event in
                    if case .manifest(let value) = event { description = value }
                    if case .subtitle(let cue) = event { captions.append(cue) }
                }
                let manifest = try #require(description)
                #expect(manifest.timestampShiftMicroseconds == 83_000)
                #expect(manifest.decodeAnchorSourceTime <= time)
                let target = Int64((time * 1_000).rounded()) + 83
                for (track, language) in [(Int32(3), "English"), (Int32(4), "French")] {
                    let current = captions.filter { cue in
                        cue.trackIndex == track &&
                        av_compare_ts(cue.start, cue.timeBase.avValue, target, AVRational(num: 1, den: 1_000)) <= 0 &&
                        av_compare_ts(cue.start + cue.duration, cue.timeBase.avValue, target, AVRational(num: 1, den: 1_000)) > 0
                    }
                    #expect(current.map(\.text) == (active == 0 ? [] : ["Native \(language) cue \(active)"]))
                }
                #expect(producer.status == .completed)
            }
        }
    }

    @Test func missingCaptionIndexRejectsSeekInsteadOfSilentlyDroppingTheSpanningCue() async throws {
        try await worker { () throws -> Void in
            let bundle = Bundle(for: RemuxBundleMarker.self)
            var source = try Data(contentsOf: #require(bundle.url(forResource: "NativeMediaProducer", withExtension: "mkv")))
            let footer = try #require(source.range(of: Data([0x1C, 0x53, 0xBB, 0x6B]), options: .backwards)).lowerBound
            for number: UInt8 in [4, 5] {
                var cursor = footer
                while let found = source.range(of: Data([0xF7, 0x81, number]), in: cursor..<source.count) {
                    source[found.upperBound - 1] = 2; cursor = found.upperBound
                }
            }
            let fixture = try RemuxFixture(sourceOverride: source)
            defer { fixture.server.stop() }
            let producer = try Producer(input: fixture.input, seekingToSourceTime: 6.5)
            #expect(throws: Producer.Failure.unsupportedSeek) { try producer.run { _ in Issue.record("Unindexed seek emitted output") } }
            #expect(producer.status == .failed)
        }
    }

    @Test func soughtGenerationCanBeCancelledAtItsFirstFragmentWithoutCompleting() async throws {
        try await worker { () throws -> Void in
            let fixture = try RemuxFixture()
            defer { fixture.server.stop() }
            let producer = try Producer(input: fixture.input, seekingToSourceTime: 6.5)
            var completed = false
            #expect(throws: Producer.Failure.cancelled) {
                try producer.run { event in
                    if case .fragment = event { producer.cancel() }
                    if case .completed = event { completed = true }
                }
            }
            #expect(!completed && producer.status == .cancelled)
        }
    }

    @Test func cancellationDuringTheFinalSinkCannotCommitCompletedStatus() async throws {
        try await worker { () throws -> Void in
            let fixture = try RemuxFixture()
            defer { fixture.server.stop() }
            let producer = try Producer(input: fixture.input)
            #expect(throws: Producer.Failure.cancelled) {
                try producer.run { if case .completed = $0 { producer.cancel() } }
            }
            #expect(producer.status == .cancelled)
        }
    }

    @Test @MainActor func mainThreadCannotStartTheBlockingProducer() async throws {
        let prepared = try await worker { () throws -> (Producer, NativeMediaRangeFixtureServer) in
            let fixture = try RemuxFixture()
            return (try Producer(input: fixture.input), fixture.server)
        }
        defer { prepared.0.cancel(); prepared.1.stop() }
        #expect(throws: Producer.Failure.invalidExecutor) { try prepared.0.run { _ in } }
        #expect(prepared.0.status == .idle)
    }

    @Test func aggregatePacketBudgetAndMalformedSubtitleFailInsteadOfDroppingTracks() async throws {
        try await worker { () throws -> Void in
            let fixture = try RemuxFixture()
            defer { fixture.server.stop() }
            let producer = try Producer(input: fixture.input, maximumBufferedBytes: 16 * 1_024)
            var completed = false
            #expect(throws: Producer.Failure.bufferLimit) {
                try producer.run { if case .completed = $0 { completed = true } }
            }
            #expect(!completed && producer.status == .failed)
        }
        try await worker { () throws -> Void in
            let bundle = Bundle(for: RemuxBundleMarker.self)
            var source = try Data(contentsOf: #require(bundle.url(forResource: "NativeMediaProducer", withExtension: "mkv")))
            let text = try #require(source.range(of: Data("Native English cue 1".utf8)))
            source[text.lowerBound] = 0xFF
            let fixture = try RemuxFixture(sourceOverride: source)
            defer { fixture.server.stop() }
            let producer = try Producer(input: fixture.input)
            var completed = false
            #expect(throws: Producer.Failure.invalidSubtitle) {
                try producer.run { if case .completed = $0 { completed = true } }
            }
            #expect(!completed && producer.status == .failed)
        }
    }

    @Test func unsupportedAudioOrSubtitleCannotEmitAnOptimisticNativeManifest() async throws {
        for codec in [AV_CODEC_ID_DTS, AV_CODEC_ID_HDMV_PGS_SUBTITLE] {
            try await worker { () throws -> Void in
                let fixture = try RemuxFixture()
                defer { fixture.server.stop() }
                try fixture.input.withContext { context in context.pointee.streams[codec == AV_CODEC_ID_DTS ? 1 : 3]!.pointee.codecpar.pointee.codec_id = codec }
                let producer = try Producer(input: fixture.input)
                var events = 0
                #expect(throws: Producer.Failure.unsupportedTracks) { try producer.run { _ in events += 1 } }
                #expect(events == 0 && producer.status == .failed)
            }
        }
    }

    @Test func downstreamFailureStopsWithoutAFalseCompletionOrLeakingItsError() async throws {
        try await worker { () throws -> Void in
            let fixture = try RemuxFixture()
            defer { fixture.server.stop() }
            let producer = try Producer(input: fixture.input)
            var completed = false
            #expect(throws: Producer.Failure.downstream) {
                try producer.run { event in
                    if case .fragment = event { throw URLError(.badURL, userInfo: [NSLocalizedDescriptionKey: "signed-url-secret"]) }
                    if case .completed = event { completed = true }
                }
            }
            #expect(!completed && producer.status == .failed)
            #expect(throws: NativeMediaInput.Failure.cancelled) { try fixture.input.withContext { _ in } }
        }
    }

    @Test func cancelledProducerAndBufferLimitsNeverStartProducing() async throws {
        try await worker { () throws -> Void in
            let fixture = try RemuxFixture()
            defer { fixture.server.stop() }
            #expect(throws: Producer.Failure.bufferLimit) { try Producer(input: fixture.input, maximumBufferedBytes: 0) }
            let producer = try Producer(input: fixture.input)
            producer.cancel()
            #expect(throws: Producer.Failure.cancelled) { try producer.run { _ in Issue.record("Cancelled producer emitted output") } }
            #expect(producer.status == .cancelled)
        }
        try await worker { () throws -> Void in
            let fixture = try RemuxFixture()
            defer { fixture.server.stop() }
            let producer = try Producer(input: fixture.input, maximumBufferedBytes: 128)
            #expect(throws: Producer.Failure.bootstrapLimit) { try producer.run { _ in Issue.record("Over-budget producer emitted output") } }
            #expect(producer.status == .failed)
        }
    }

    private static func sequenceHash(_ packets: [Data]) -> String {
        var hash = SHA256()
        for packet in packets { hash.update(data: Data(SHA256.hash(data: packet))) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func packets(_ url: URL, trackIndex: Int32? = nil) throws -> (payloads: [Data], presentations: [Double]) {
        var context: UnsafeMutablePointer<AVFormatContext>?
        var packet = av_packet_alloc()
        defer { av_packet_free(&packet); avformat_close_input(&context) }
        try #require(avformat_open_input(&context, url.path, nil, nil) >= 0)
        let input = try #require(context), value = try #require(packet)
        try #require(avformat_find_stream_info(input, nil) >= 0)
        var payloads: [Data] = [], presentations: [Double] = []
        while payloads.count < 2_000 {
            let result = av_read_frame(input, value)
            if result == -541_478_725 { break }
            try #require(result >= 0)
            let packet = value.pointee
            if let trackIndex, packet.stream_index != trackIndex { av_packet_unref(value); continue }
            let stream = input.pointee.streams[Int(packet.stream_index)]!
            try #require(packet.data != nil && packet.size > 0 && packet.pts != Int64.min)
            payloads.append(Data(bytes: packet.data!, count: Int(packet.size)))
            presentations.append(Double(packet.pts) * Double(stream.pointee.time_base.num) / Double(stream.pointee.time_base.den))
            av_packet_unref(value)
        }
        return (payloads, presentations)
    }
}

private final class RemuxBundleMarker: NSObject {}
private struct ExpectedRemuxTrack: Decodable {
    let packetCount: Int
    let payloadSequenceSHA256: String
    let presentations: [Int64]
    let timeBaseNumerator: Int32
    let timeBaseDenominator: Int32
}
private struct FirstNativeFragment: Sendable {
    let root: URL
    let url: URL
    let expectedPresentation: Double
    var nativeAssetDecodeOrigin: Double = 0
}
private struct RemuxFixture {
    let source: Data
    let expected: [String: ExpectedRemuxTrack]
    let server: NativeMediaRangeFixtureServer
    let input: NativeMediaInput
    init(sourceOverride: Data? = nil, resource: String = "NativeMediaProducer") throws {
        let bundle = Bundle(for: RemuxBundleMarker.self)
        source = try sourceOverride ?? Data(contentsOf: #require(bundle.url(forResource: resource, withExtension: "mkv")))
        expected = try JSONDecoder().decode([String: ExpectedRemuxTrack].self, from: Data(contentsOf:
            #require(bundle.url(forResource: "NativeMediaProducerManifest", withExtension: "json"))))
        server = try NativeMediaRangeFixtureServer(media: source)
        do {
            let url = try server.start()
            let reader = try NativeMediaHTTPRangeReader(stream:
                Fixtures.stream(url: url.absoluteString, fileName: resource == "NativeMediaSeekableAVC" ? "fixture.H264.mkv" : "fixture.HEVC.mkv").markingTrustedConfiguredServerURL(), chunkBytes: 4_096)
            input = try NativeMediaInput(reader: reader)
        } catch { server.stop(); throw error }
    }
}

private final class RemuxBackpressureControl: @unchecked Sendable {
    struct Snapshot: Sendable { let producer: NativeMediaRemuxProducer; let server: NativeMediaRangeFixtureServer }
    let waiting = DispatchSemaphore(value: 0)
    let proceed = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var state: Snapshot?
    private var completed = false
    var snapshot: Snapshot? { lock.withLock { state } }
    var didComplete: Bool { lock.withLock { completed } }
    func install(producer: NativeMediaRemuxProducer, server: NativeMediaRangeFixtureServer) { lock.withLock { state = Snapshot(producer: producer, server: server) } }
    func markCompletion() { lock.withLock { completed = true } }
}

private func worker<T: Sendable>(_ operation: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async { continuation.resume(with: Result(catching: operation)) }
    }
}
