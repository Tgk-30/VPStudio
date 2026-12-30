import AVFoundation
import CoreVideo
import Foundation
import Testing
@testable import VPStudio

@Suite("Ready High 10 progressive delivery", .serialized)
struct NativeProgressiveHigh10RangeTests {
    private enum FixtureFailure: Error { case redundantResolution }

    @Test(arguments: [false, true])
    @MainActor func readyExtensionlessDeliveryPreservesTheFileAndBoundsStartupReads(changedSize: Bool) async throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
        let bytes = try Data(contentsOf: root.appendingPathComponent("Fixtures/NativeMedia/NativeProgressive.Hi10P.mp4"))
        let origin = try NativeMediaRangeFixtureServer(media: bytes, mediaPath: "/api/external-stream/fixture/opaque",
            avAssetContentType: "video/mp4", rangeResponseDelay: 0.02)
        defer { origin.stop() }
        let url = try origin.start()
        let length = Int64(bytes.count + (changedSize ? 17 : 0))
        let name = "Series.S02E03.Hi10P.mp4"
        let context = try #require(StreamRecoveryContext(infoHash: String(repeating: "a", count: 40),
            seasonNumber: 2, episodeNumber: 3, mediaID: "tmdb-100", mediaType: .series,
            resolvedFileName: name, resolvedFileSizeBytes: length, resolutionAuthority: .yawfStream,
            reuseExistingTransferOnly: true))
        let stream = StreamInfo(streamURL: url, quality: .sd, codec: .h264, audio: .unknown, source: .unknown,
            hdr: .sdr, fileName: name, sizeBytes: length, debridService: "yawfStream", recoveryContext: context)
            .markingTrustedConfiguredServerURL(issuedReadyFile: true)
        let bridge = PlayerEngineSelector().supportsNativeBridge(for: stream)
        try #require(bridge && url.pathExtension.isEmpty)
        #expect(NativeMediaVODSession.readyNativeRangeLength(stream) == length)
        let engine = AVPlayerEngine(resolveStream: { _ in throw FixtureFailure.redundantResolution })
        let resume = 2.2
        if changedSize {
            await #expect(throws: NativeStreamDeliveryIssue.fileChanged) {
                let prepared = try await engine.prepare(stream: stream, remuxMatroska: bridge, sourceTime: resume)
                await AVPlayerEngine.discardPreparedSession(prepared)
            }
            let requests = origin.receivedRequests
            #expect(requests.count == 1 && requests.first?.lowercased().contains("range: bytes=0-32767\r\n") == true)
            return
        }

        let before = ProcessInfo.processInfo.systemUptime
        let prepared = try await engine.prepare(stream: stream, remuxMatroska: bridge, sourceTime: resume)
        let seconds = ProcessInfo.processInfo.systemUptime - before
        let player = try #require(prepared.avPlayer)
        let item = try #require(player.currentItem as? NativeMediaVODPlayerItem)
        let session = item.nativeMediaSession
        player.isMuted = true
        player.volume = 0
        defer { player.pause(); player.replaceCurrentItem(with: nil); session.stop() }
        let requests = origin.receivedRequests.map { $0.lowercased() }
        let ranges = requests.compactMap { header -> ClosedRange<Int>? in
            guard let line = header.components(separatedBy: "\r\n").first(where: { $0.hasPrefix("range: bytes=") })
            else { return nil }
            let values = line.dropFirst("range: bytes=".count).split(separator: "-").compactMap { Int($0) }
            guard values.count == 2, values[0] >= 0, values[1] >= values[0] else { return nil }
            return values[0]...values[1]
        }
        let delivered = origin.responseBodyByteCount
        print("HIGH10_READY_RANGE prepare=\(seconds) served=\(delivered) source=\(bytes.count) ranges=\(ranges)")
        #expect(ranges.first == 0...32767 && ranges.count == requests.count)
        #expect(requests.allSatisfy { !$0.contains("\r\nauthorization:") && !$0.contains("\r\ncookie:") })
        #expect(ranges.allSatisfy { $0.count <= 300_000 }, "Do not request a full megabyte for a two-second indexed entry")
        #expect(delivered < bytes.count, "Preparing the resume must not transfer the entire file's byte count")
        #expect(session.snapshot.videoEncodingAttempts == 1)
        let master = String(decoding: try await session.resource(.master), as: UTF8.self)
        #expect(master.contains("TIME-OFFSET=2.200000") && master.contains("hvc1.2.") && master.contains("wvtt"))

        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        ])
        item.add(output)
        defer { item.remove(output) }
        try #require(try await item.asset.loadTracks(withMediaType: .audio).isEmpty)
        try await AVPlayerEngine.waitUntilItemReady(player: player, timeout: 12)
        try #require(await AVPlayerSeekRequest(player: player, to: resume).wait(timeout: .seconds(8)) == .completed)
        player.playImmediately(atRate: 1)
        let deadline = ContinuousClock.now + .seconds(8)
        var first: Double?, last = -1.0
        while ContinuousClock.now < deadline, last < resume + 0.4 {
            var pts = CMTime.invalid
            if let frame = output.copyPixelBuffer(forItemTime: player.currentTime(), itemTimeForDisplay: &pts),
               pts.seconds > last {
                #expect(CVPixelBufferGetPixelFormatType(frame) == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange)
                first = first ?? pts.seconds
                last = pts.seconds
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        print("HIGH10_READY_FRAME first=\(first ?? -1) last=\(last)")
        #expect((2.19...2.35).contains(first ?? -1) && last >= 2.6)
        await AVPlayerEngine.discardPreparedSession(prepared)
        await session.shutdown()
        #expect(session.snapshot.activeJobs == 0)
    }
}
