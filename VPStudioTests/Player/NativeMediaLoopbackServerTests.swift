import Foundation
import AVFoundation
import CoreVideo
import CryptoKit
import Darwin
import Testing
@testable import VPStudio

@Suite("Native media session loopback delivery", .serialized)
struct NativeMediaLoopbackServerTests {
    typealias Server = NativeMediaLoopbackServer

    @Test func realHTTPHandlesFullHeadSingleRangesAndDoesNotLeakProviderErrors() async throws {
        let bytes = Data((0..<150_000).map { UInt8($0 % 251) })
        let trace = LoopbackProviderTrace()
        let server = try Server { resource in
            trace.record(resource)
            if resource == .master { return bytes }
            if resource == .playlist(track: 1) { throw Server.Failure.resourceUnavailable }
            throw URLError(.badURL, userInfo: [NSLocalizedDescriptionKey: "private-source-bearer"])
        }
        defer { server.stop() }
        let url = try await server.start()
        #expect(url.host == "127.0.0.1" && url.port != nil)
        let full = try await fetch(url)
        #expect(full.0 == bytes && full.1.statusCode == 200)
        #expect(full.1.value(forHTTPHeaderField: "Cache-Control") == "no-store")
        #expect(full.1.value(forHTTPHeaderField: "Access-Control-Allow-Origin") == nil)
        let partial = try await fetch(url, fields: ["Range": "bytes=65530-131080"])
        #expect(partial.0 == bytes.subdata(in: 65_530..<131_081) && partial.1.statusCode == 206)
        #expect(partial.1.value(forHTTPHeaderField: "Content-Range") == "bytes 65530-131080/150000")
        let suffix = try await fetch(url, fields: ["Range": "bytes=-11"])
        #expect(suffix.0 == bytes.suffix(11) && suffix.1.statusCode == 206)
        let head = try await fetch(url, method: "HEAD", fields: ["Range": "bytes=0-1"])
        #expect(head.0.isEmpty && head.1.statusCode == 200 && head.1.expectedContentLength == Int64(bytes.count))
        let invalid = try await fetch(url, fields: ["Range": "bytes=150000-"])
        #expect(invalid.0.isEmpty && invalid.1.statusCode == 416)
        #expect(invalid.1.value(forHTTPHeaderField: "Content-Range") == "bytes */150000")
        let missing = try await fetch(url.deletingLastPathComponent().appendingPathComponent("t1/index.m3u8"))
        #expect(missing.0.isEmpty && missing.1.statusCode == 404)
        for _ in 0..<6 {
            let failed = try await fetch(url.deletingLastPathComponent().appendingPathComponent("t2/index.m3u8"))
            #expect(failed.0.isEmpty && failed.1.statusCode == 503)
            #expect(!String(describing: failed.1.allHeaderFields).contains("private-source"))
        }
        // Failed providers must not permanently consume the four load slots.
        #expect(try await fetch(url).0 == bytes)
        try await waitUntil { server.snapshot.activeConnections == 0 && server.snapshot.activeLoads == 0 }
    }

    @Test func requestsCannotEscapeTheCapabilityOrTurnTheListenerIntoAProxy() async throws {
        let trace = LoopbackProviderTrace()
        let server = try Server { resource in trace.record(resource); return Data("owned".utf8) }
        defer { server.stop() }
        let url = try await server.start(), port = try #require(url.port)
        let cases: [(String, String, Int)] = [
            ("GET", "/vp/other/master.m3u8", 404), ("GET", "/private/data", 404),
            ("GET", url.absoluteString, 404), ("POST", url.path, 405),
        ]
        for (method, target, status) in cases {
            let reply = try await raw(url, bytes: Data("\(method) \(target) HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\n\r\n".utf8))
            #expect(String(decoding: reply, as: UTF8.self).hasPrefix("HTTP/1.1 \(status) "))
        }
        for field in ["Host: unrelated.example:\(port)", "Host: 127.0.0.1:\(port)\r\nOrigin: https://unrelated.example",
                      "Host: 127.0.0.1:\(port)\r\nAuthorization: Bearer never-forward"] {
            let reply = try await raw(url, bytes: Data("GET \(url.path) HTTP/1.1\r\n\(field)\r\n\r\n".utf8))
            #expect(String(decoding: reply, as: UTF8.self).hasPrefix("HTTP/1.1 403 "))
        }
        #expect(trace.resources.isEmpty)
        server.stop(); server.stop()
        #expect(server.snapshot.stopped && server.snapshot.activeConnections == 0 && server.snapshot.activeLoads == 0)
        await #expect(throws: (any Error).self) { try await fetch(url) }
        await #expect(throws: Server.Failure.stopped) { try await server.start() }
    }

    @Test func coalescesConcurrentResourcesButKeepsClientRangesSeparate() async throws {
        let trace = LoopbackProviderTrace(), gate = LoopbackLoadGate()
        let server = try Server { resource in
            trace.record(resource)
            try await gate.wait()
            return Data(0..<100)
        }
        defer { gate.release(); server.stop() }
        let url = try await server.start()
        let first = Task { try await fetch(url, fields: ["Range": "bytes=0-7"]) }
        let second = Task { try await fetch(url, fields: ["Range": "bytes=-7"]) }
        try await waitUntil { server.snapshot.activeConnections == 2 && server.snapshot.acceptedRequests == 2 }
        #expect(server.snapshot.activeLoads == 1 && trace.resources == [.master])
        gate.release()
        let a = try await first.value, b = try await second.value
        #expect(a.0 == Data(0..<8) && b.0 == Data(93..<100))
        #expect(a.1.statusCode == 206 && b.1.statusCode == 206)
        try await waitUntil { server.snapshot.activeLoads == 0 && server.snapshot.activeConnections == 0 }
    }

    @Test func stopAndDeadlinesCancelProvidersWithoutLettingCancelledLoadsAccumulate() async throws {
        let trace = LoopbackProviderTrace(), gate = LoopbackLoadGate()
        let server = try Server(responseTimeout: 0.15) { resource in
            trace.record(resource)
            do { try await gate.wait() }
            catch { trace.cancelled(); throw error }
            return Data("not-delivered".utf8)
        }
        defer { gate.release(); server.stop() }
        let url = try await server.start()
        let session = makeSession(timeout: 0.4)
        defer { session.invalidateAndCancel() }
        for _ in 0..<5 {
            let task = Task { try await session.data(from: url) }
            _ = try? await task.value
            try await waitUntil { server.snapshot.activeConnections == 0 && server.snapshot.activeLoads == 0 }
        }
        #expect(trace.cancellations >= 5)
        let pending = Task { try await session.data(from: url) }
        try await waitUntil { server.snapshot.activeLoads == 1 }
        server.stop()
        _ = try? await pending.value
        try await waitUntil { trace.cancellations == trace.resources.count }
        #expect(server.snapshot.stopped && server.snapshot.activeLoads == 0 && server.snapshot.activeConnections == 0)
    }

    @Test func rejectsOversizedResourcesAndBoundsConnectionsAndPendingLoadSlots() async throws {
        let oversized = try Server { _ in Data(repeating: 1, count: 1_024 * 1_024 + 1) }
        let tooLargeURL = try await oversized.start()
        defer { oversized.stop() }
        let rejected = try await fetch(tooLargeURL)
        #expect(rejected.1.statusCode == 503 && rejected.0.isEmpty)

        let gate = LoopbackLoadGate(), trace = LoopbackProviderTrace()
        let server = try Server { resource in trace.record(resource); try await gate.wait(); return Data([7]) }
        defer { gate.release(); server.stop() }
        let url = try await server.start(), base = url.deletingLastPathComponent()
        let tasks = (0..<4).map { index in Task { try await fetch(base.appendingPathComponent("t\(index)/index.m3u8")) } }
        try await waitUntil { server.snapshot.activeLoads == 4 }
        #expect(server.snapshot.activeConnections == 4 && trace.resources.count == 4)
        let extra = Task { try await fetch(url) }
        try await waitUntil { server.snapshot.pendingRequests == 1 }
        #expect(server.snapshot.activeLoads == 4 && server.snapshot.activeConnections == 5 && trace.resources.count == 4)
        gate.release()
        for task in tasks { #expect(try await task.value.0 == Data([7])) }
        #expect(try await extra.value.0 == Data([7]))
        #expect(server.snapshot.queuedRequests == 1 && server.snapshot.busyResponses == 0)
        try await waitUntil { server.snapshot.activeConnections == 0 && server.snapshot.activeLoads == 0 }
    }

    @Test func aSharedRenditionBurstDoesNotLoseTransportConnections() async throws {
        let gate = LoopbackLoadGate(), trace = LoopbackProviderTrace()
        let server = try Server { resource in trace.record(resource); try await gate.wait(); return Data([3, 4, 5]) }
        defer { gate.release(); server.stop() }
        let url = try await server.start()
        let tasks = (0..<8).map { _ in Task { try await fetch(url) } }
        try await waitUntil { server.snapshot.acceptedRequests == 8 }
        #expect(server.snapshot.activeConnections == 8 && server.snapshot.activeLoads == 1)
        #expect(trace.resources.count == 1 && server.snapshot.rejectedConnections == 0)
        gate.release()
        for task in tasks { #expect(try await task.value.0 == Data([3, 4, 5])) }
        try await waitUntil { server.snapshot.activeConnections == 0 && server.snapshot.activeLoads == 0 }
    }

    @Test func partialHeadersStillHaveAHardTwelveConnectionLimit() async throws {
        let trace = LoopbackProviderTrace()
        let server = try Server(headerTimeout: 1) { resource in trace.record(resource); return Data([1]) }
        defer { server.stop() }
        let url = try await server.start()
        let tasks = (0..<12).map { _ in Task { try await raw(url, bytes: Data("GET ".utf8)) } }
        try await waitUntil { server.snapshot.activeConnections == 12 }
        let extra = try await raw(url, bytes: Data("GET ".utf8))
        #expect(extra.isEmpty && server.snapshot.rejectedConnections == 1)
        #expect(server.snapshot.activeConnections <= 12 && server.snapshot.activeLoads == 0 && trace.resources.isEmpty)
        for task in tasks { #expect(try await task.value.isEmpty) }
        try await waitUntil { server.snapshot.activeConnections == 0 }
    }

    @Test func stoppingRevokesQueuedRequestsWithoutStartingTheirProviders() async throws {
        let gate = LoopbackLoadGate(), trace = LoopbackProviderTrace()
        let server = try Server { resource in trace.record(resource); try await gate.wait(); return Data([7]) }
        defer { gate.release(); server.stop() }
        let url = try await server.start(), base = url.deletingLastPathComponent()
        let active = (0..<4).map { index in Task { try await fetch(base.appendingPathComponent("t\(index)/index.m3u8")) } }
        try await waitUntil { server.snapshot.activeLoads == 4 }
        let queued = Task { try await fetch(url) }
        try await waitUntil { server.snapshot.pendingRequests == 1 }
        server.stop()
        #expect(server.snapshot.pendingRequests == 0 && server.snapshot.activeConnections == 0 && server.snapshot.activeLoads == 0)
        for task in active { _ = try? await task.value }
        _ = try? await queued.value
        #expect(trace.resources.count == 4)
    }

    @Test func aPartialHeaderExpiresWithoutCallingTheResourceProvider() async throws {
        let trace = LoopbackProviderTrace()
        let server = try Server(headerTimeout: 0.1) { resource in trace.record(resource); return Data() }
        defer { server.stop() }
        let url = try await server.start()
        let result = try await raw(url, bytes: Data("GET ".utf8))
        #expect(result.isEmpty && trace.resources.isEmpty)
        try await waitUntil { server.snapshot.activeConnections == 0 }
    }

    @Test func slicedDataUsesBodyRelativeOffsetsAndTheServerDoesNotRetainItself() async throws {
        let source = Data((0..<150_007).map { UInt8($0 % 251) }), bytes = source.dropFirst(7)
        #expect(bytes.startIndex == 7)
        var server: Server? = try Server { _ in bytes }
        weak var weakServer = server
        let url = try await #require(server).start()
        let full = try await fetch(url)
        #expect(full.0 == Data(bytes))
        let slice = try await fetch(url, fields: ["Range": "bytes=65530-131080"])
        #expect(slice.0 == source.subdata(in: 65_537..<131_088))
        let deadline = ContinuousClock.now + .seconds(5)
        while weakServer?.snapshot.activeConnections != 0 {
            try #require(ContinuousClock.now < deadline)
            try await Task.sleep(for: .milliseconds(10))
        }
        server = nil
        while weakServer != nil && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(weakServer == nil)
        await #expect(throws: (any Error).self) { try await fetch(url) }
    }

    @Test func cancellationIgnoringProvidersCannotAccumulateMoreThanFourLoads() async throws {
        let gate = LoopbackNonCooperativeGate(), trace = LoopbackProviderTrace()
        let server = try Server(responseTimeout: 0.1) { resource in
            trace.record(resource)
            await gate.wait()
            return Data([1])
        }
        defer { gate.release(); server.stop() }
        let url = try await server.start(), base = url.deletingLastPathComponent()
        for index in 0..<4 {
            _ = try await raw(url, bytes: Data("GET \(base.path)/t\(index)/index.m3u8 HTTP/1.1\r\nHost: 127.0.0.1:\(url.port!)\r\n\r\n".utf8))
        }
        try await waitUntil { server.snapshot.activeConnections == 0 }
        #expect(server.snapshot.activeLoads == 4 && trace.resources.count == 4)
        let rejected = try await fetch(url)
        #expect(rejected.1.statusCode == 503 && trace.resources.count == 4)
        gate.release()
        try await waitUntil { server.snapshot.activeLoads == 0 }
        #expect(try await fetch(url).0 == Data([1]))
    }

    @MainActor @Test func realRemuxResourcesPlayAndSeekAsNativeVODWithBothAudioAndSubtitleRenditions() async throws {
        // A small completed fixture is a transport/native-client countercontrol,
        // not the shipping on-demand VOD planner or a whole-movie startup copy.
        let fixture = try await Task.detached { try Self.remuxedFixtureResources() }.value
        let resources = fixture.resources
        let reference = try await Self.referenceFrames(resources)
        let trace = LoopbackProviderTrace()
        let server = try Server { resource in
            trace.record(resource)
            return try #require(resources[resource], "Native client requested an undeclared fixture resource")
        }
        defer { server.stop() }
        let url = try await server.start()
        let item = AVPlayerItem(url: url)
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        item.add(output)
        let player = silentFixturePlayer(item)
        defer { player.pause(); player.replaceCurrentItem(with: nil); item.remove(output) }
        let readyDeadline = ContinuousClock.now + .seconds(15)
        while item.status == .unknown {
            try #require(ContinuousClock.now < readyDeadline, "Native HLS readiness exceeded its bound")
            try await Task.sleep(for: .milliseconds(25))
        }
        try #require(item.status == .readyToPlay, "Actual native HLS item did not become ready")
        let audio = try #require(try await item.asset.loadMediaSelectionGroup(for: .audible))
        let subtitles = try #require(try await item.asset.loadMediaSelectionGroup(for: .legible))
        #expect(audio.options.count == 2 && subtitles.options.count == 2)
        #expect(Set(audio.options.compactMap(\.extendedLanguageTag)) == ["en", "fr"])
        #expect(Set(subtitles.options.compactMap(\.extendedLanguageTag)) == ["en", "fr"])
        item.select(subtitles.options.first { $0.extendedLanguageTag == "fr" }, in: subtitles)
        player.play()
        let first = try await nativePicture(player: player, output: output, after: 0.5)
        #expect(first.time > 0 && first.distinctBytes > 4)
        let firstMatches = reference.filter { $0.hash == first.hash }.map(\.time)
        try #require(!firstMatches.isEmpty, "HLS pixels must match an independently decoded source fragment frame")
        player.pause()
        let sought = await player.seek(to: CMTime(seconds: 8.5, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        try #require(sought)
        player.play()
        let later = try await nativePicture(player: player, output: output, after: 8.5)
        #expect(later.time >= 8.5 && later.time < 10.5 && later.distinctBytes > 4)
        let laterMatches = reference.filter { $0.hash == later.hash }.map(\.time)
        try #require(!laterMatches.isEmpty, "Sought HLS pixels must match an independently decoded source fragment frame")
        #expect(player.currentItem === item)
        #expect(item.currentMediaSelection.selectedMediaOption(in: subtitles)?.extendedLanguageTag == "fr")
        let duration = CMTimeGetSeconds(item.duration)
        #expect(duration > 11 && duration < 13)
        #expect(item.seekableTimeRanges.contains { CMTimeRangeGetEnd($0.timeRangeValue).seconds > 11 })
        #expect(trace.resources.contains(.master) && trace.resources.contains(.playlist(track: 0)))
        #expect(trace.resources.contains { if case .segment(track: 0, sequence: _) = $0 { return true }; return false })
        #expect(trace.resources.contains { if case .subtitle(track: 4, sequence: _) = $0 { return true }; return false })
        print("LOOPBACK_NATIVE_HLS firstPTS=\(first.time) soughtPTS=\(later.time) duration=\(duration) audio=\(audio.options.count) subtitles=\(subtitles.options.count) selected=fr identityRetained=true")
        print("LOOPBACK_CLOCK nativeFirst=\(first.time) codedMatches=\(firstMatches) nativeSeek=\(later.time) codedMatches=\(laterMatches) shift=\(fixture.shift) sourceMatches=\(laterMatches.map { $0 - fixture.shift }) referenceFrames=\(reference.count)")
    }

    @MainActor func nativePicture(player: AVPlayer, output: AVPlayerItemVideoOutput, after minimum: Double) async throws -> (time: Double, distinctBytes: Int, hash: String) {
        let deadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < deadline {
            let time = player.currentTime()
            var displayed = CMTime.invalid
            if time.seconds > minimum, let picture = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: &displayed) {
                let bytes = try Self.activePictureBytes(picture)
                return (displayed.seconds, Set(bytes).count, Self.pictureHash(bytes))
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        print("NATIVE_LIFETIME pictureTimeout minimum=\(minimum) time=\(player.currentTime().seconds) rate=\(player.rate) timeControl=\(player.timeControlStatus.rawValue) itemStatus=\(player.currentItem?.status.rawValue ?? -1)")
        throw LoopbackFixtureFailure.noDecodedPicture
    }

    static func remuxedFixtureResources(resource: String = "NativeMediaSeekableAVC") throws -> (resources: [NativeMediaLoopbackResource: Data], shift: Double) {
        let bundle = Bundle(for: LoopbackBundleMarker.self)
        let source = try Data(contentsOf: #require(bundle.url(forResource: resource, withExtension: "mkv")))
        let origin = try NativeMediaRangeFixtureServer(media: source)
        defer { origin.stop() }
        let url = try origin.start()
        let reader = try NativeMediaHTTPRangeReader(stream: Fixtures.stream(url: url.absoluteString, fileName: resource + ".mkv").markingTrustedConfiguredServerURL(), chunkBytes: 65_536)
        let input = try NativeMediaInput(reader: reader), producer = try NativeMediaRemuxProducer(input: input)
        var result: [NativeMediaLoopbackResource: Data] = [:], manifest: NativeMediaRemuxProducer.Manifest?
        var fragments: [Int32: [NativeMediaRemuxProducer.Fragment]] = [:], cues: [Int32: [NativeMediaRemuxProducer.SubtitleCue]] = [:]
        try producer.run { event in
            switch event {
            case .manifest(let value): manifest = value
            case .initialization(let value): result[.initialization(track: value.trackIndex)] = value.bytes
            case .fragment(let value):
                result[.segment(track: value.trackIndex, sequence: value.sequence)] = value.bytes
                fragments[value.trackIndex, default: []].append(value)
            case .subtitle(let value): cues[value.trackIndex, default: []].append(value)
            case .completed: break
            }
        }
        let info = try #require(manifest)
        #expect(producer.status == .completed && info.tracks.count == 5)
        let initialization = try #require(result[.initialization(track: 0)])
        var codecs = ""
        if let configuration = initialization.range(of: Data("avcC".utf8)) {
            let start = configuration.upperBound
            codecs = ",CODECS=\"avc1." + initialization[(start + 1)..<(start + 4)].map { String(format: "%02x", $0) }.joined() + ",mp4a.40.2\""
        }
        var master = "#EXTM3U\n#EXT-X-VERSION:7\n"
        for track in info.tracks where track.codec == .aac || track.codec == .subRip {
            let audio = track.codec == .aac, language = track.language == "eng" ? "en" : "fr"
            let name = language == "en" ? "English" : "French"
            master += "#EXT-X-MEDIA:TYPE=\(audio ? "AUDIO" : "SUBTITLES"),GROUP-ID=\"\(audio ? "audio" : "subs")\",NAME=\"\(name)\",LANGUAGE=\"\(language)\",DEFAULT=\(language == "en" ? "YES" : "NO"),AUTOSELECT=YES,URI=\"t\(track.index)/index.m3u8\"\n"
        }
        master += "#EXT-X-STREAM-INF:BANDWIDTH=2000000\(codecs),AUDIO=\"audio\",SUBTITLES=\"subs\"\nt0/index.m3u8\n"
        result[.master] = Data(master.utf8)
        for (track, values) in fragments {
            let durations = values.map { Double($0.timing.duration) * Double($0.timeBase.numerator) / Double($0.timeBase.denominator) }
            let maximum = Int(ceil(try #require(durations.max())))
            var playlist = "#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-PLAYLIST-TYPE:VOD\n#EXT-X-TARGETDURATION:\(maximum)\n#EXT-X-MEDIA-SEQUENCE:0\n#EXT-X-MAP:URI=\"init.mp4\"\n"
            for (value, duration) in zip(values, durations) {
                playlist += String(format: "#EXTINF:%.6f,\ns%d.m4s\n", locale: Locale(identifier: "en_US_POSIX"), duration, value.sequence)
            }
            result[.playlist(track: track)] = Data((playlist + "#EXT-X-ENDLIST\n").utf8)
        }
        for (track, trackCues) in cues {
            var playlist = "#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-PLAYLIST-TYPE:VOD\n#EXT-X-TARGETDURATION:2\n#EXT-X-MEDIA-SEQUENCE:0\n"
            for index in 0..<7 {
                let first = Int64(index * 2_000), last = min(12_200, first + 2_000)
                guard last > first else { continue }
                result[.subtitle(track: track, sequence: index)] = try NativeSubtitleWebVTT.data(cues: trackCues, intervalStartMilliseconds: first, intervalEndMilliseconds: last)
                playlist += String(format: "#EXTINF:%.3f,\ns%d.vtt\n", locale: Locale(identifier: "en_US_POSIX"), Double(last - first) / 1_000, index)
            }
            result[.playlist(track: track)] = Data((playlist + "#EXT-X-ENDLIST\n").utf8)
        }
        return (result, Double(info.timestampShiftMicroseconds) / 1_000_000)
    }

    struct ReferenceFrame: Sendable { let time: Double; let hash: String }

    static func referenceFrames(_ resources: [NativeMediaLoopbackResource: Data], timeRange: CMTimeRange? = nil,
                                pixelFormat: OSType = kCVPixelFormatType_32BGRA) async throws -> [ReferenceFrame] {
        var movie = try #require(resources[.initialization(track: 0)])
        for sequence in 0..<100 {
            guard let fragment = resources[.segment(track: 0, sequence: sequence)] else { break }
            movie.append(fragment)
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("VPStudio-HLS-clock-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("reference.mp4")
        try movie.write(to: url)
        let asset = AVURLAsset(url: url)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        return try await Task.detached {
            let reader = try AVAssetReader(asset: asset)
            if let timeRange { reader.timeRange = timeRange }
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: pixelFormat])
            reader.add(output); try #require(reader.startReading())
            defer { reader.cancelReading() }
            var frames: [ReferenceFrame] = []
            while let sample = output.copyNextSampleBuffer() {
                try #require(frames.count < 1_000)
                let picture = try #require(CMSampleBufferGetImageBuffer(sample))
                frames.append(ReferenceFrame(time: CMSampleBufferGetPresentationTimeStamp(sample).seconds,
                    hash: pictureHash(try activePictureBytes(picture))))
            }
            try #require(reader.status == .completed)
            return frames
        }.value
    }

    private static func activePictureBytes(_ picture: CVPixelBuffer) throws -> Data {
        let format = CVPixelBufferGetPixelFormatType(picture)
        try #require(format == kCVPixelFormatType_32BGRA || format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        let width = CVPixelBufferGetWidth(picture), height = CVPixelBufferGetHeight(picture)
        try #require((width == 64 && height == 48) || (width == 1_280 && height == 720))
        CVPixelBufferLockBaseAddress(picture, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(picture, .readOnly) }
        let planar = format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        let rowBytes = width * (planar ? 1 : 4)
        let base = try #require(planar ? CVPixelBufferGetBaseAddressOfPlane(picture, 0) : CVPixelBufferGetBaseAddress(picture))
        let stride = planar ? CVPixelBufferGetBytesPerRowOfPlane(picture, 0) : CVPixelBufferGetBytesPerRow(picture)
        try #require(stride >= rowBytes)
        var bytes = Data()
        for row in 0..<height { bytes.append(base.advanced(by: row * stride).assumingMemoryBound(to: UInt8.self), count: rowBytes) }
        return bytes
    }

    private static func pictureHash(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    private func fetch(_ url: URL, method: String = "GET", fields: [String: String] = [:]) async throws -> (Data, HTTPURLResponse) {
        let session = makeSession()
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url); request.httpMethod = method
        for (key, value) in fields { request.setValue(value, forHTTPHeaderField: key) }
        let reply = try await session.data(for: request)
        return (reply.0, try #require(reply.1 as? HTTPURLResponse))
    }

    private func makeSession(timeout: TimeInterval = 3) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil; configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil; configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = timeout; configuration.timeoutIntervalForResource = timeout
        return URLSession(configuration: configuration)
    }

    private func waitUntil(_ predicate: @escaping @Sendable () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !predicate() {
            try #require(ContinuousClock.now < deadline, "Bounded loopback acceptance state did not arrive")
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func raw(_ url: URL, bytes: Data) async throws -> Data {
        let port = try #require(url.port)
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
                    guard socket >= 0 else { throw URLError(.cannotConnectToHost) }
                    defer { Darwin.close(socket) }
                    var timeout = timeval(tv_sec: 2, tv_usec: 0), noSignal: Int32 = 1
                    setsockopt(socket, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout.size(ofValue: timeout)))
                    setsockopt(socket, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout.size(ofValue: timeout)))
                    setsockopt(socket, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout.size(ofValue: noSignal)))
                    var address = sockaddr_in(); address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                    address.sin_family = sa_family_t(AF_INET); address.sin_port = UInt16(port).bigEndian
                    inet_pton(AF_INET, "127.0.0.1", &address.sin_addr)
                    let result = withUnsafePointer(to: &address) { pointer in
                        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(socket, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
                    }
                    guard result == 0 else { throw URLError(.cannotConnectToHost) }
                    try bytes.withUnsafeBytes { buffer in
                        var sent = 0
                        while sent < bytes.count {
                            let count = Darwin.send(socket, buffer.baseAddress!.advanced(by: sent), bytes.count - sent, 0)
                            if count < 0, errno == ECONNRESET || errno == EPIPE { return }
                            guard count > 0 else { throw URLError(.networkConnectionLost) }
                            sent += count
                        }
                    }
                    var reply = Data(), buffer = [UInt8](repeating: 0, count: 4_096)
                    while reply.count < 32_768 {
                        let count = Darwin.recv(socket, &buffer, buffer.count, 0)
                        if count == 0 || count < 0 && errno == ECONNRESET { break }
                        guard count > 0 else { throw URLError(.timedOut) }
                        reply.append(contentsOf: buffer.prefix(count))
                    }
                    continuation.resume(returning: reply)
                } catch { continuation.resume(throwing: error) }
            }
        }
    }
}

private final class LoopbackBundleMarker: NSObject {}
private enum LoopbackFixtureFailure: Error { case noDecodedPicture }

private final class LoopbackProviderTrace: @unchecked Sendable {
    private let lock = NSLock()
    private var calls: [NativeMediaLoopbackResource] = []
    private var cancelledCalls = 0
    var resources: [NativeMediaLoopbackResource] { lock.withLock { calls } }
    var cancellations: Int { lock.withLock { cancelledCalls } }
    func record(_ resource: NativeMediaLoopbackResource) { lock.withLock { calls.append(resource) } }
    func cancelled() { lock.withLock { cancelledCalls += 1 } }
}

private final class LoopbackLoadGate: @unchecked Sendable {
    private let lock = NSLock()
    private var released = false
    func release() { lock.withLock { released = true } }
    func wait() async throws {
        while !lock.withLock({ released }) { try await Task.sleep(for: .milliseconds(5)) }
        try Task.checkCancellation()
    }
}

private final class LoopbackNonCooperativeGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuations: [CheckedContinuation<Void, Never>] = []
    private var released = false
    func wait() async {
        await withCheckedContinuation { continuation in
            let immediate = lock.withLock {
                if released { return true }
                continuations.append(continuation)
                return false
            }
            if immediate { continuation.resume() }
        }
    }
    func release() {
        let waiting = lock.withLock {
            released = true
            let result = continuations; continuations.removeAll()
            return result
        }
        waiting.forEach { $0.resume() }
    }
}
