import AVFoundation
import Foundation
import Libavcodec
import Libavutil
import Testing
@testable import VPStudio

/// The headset's AV1 decoder stops in mid-film: the film goes on from the
/// picture on screen. The stand-in draws plain pictures, so the first dav1d
/// picture after it is recognisable. The fixture has no audio track.
@Suite("AV1 hardware stops in mid-film", .serialized)
@MainActor
struct NativeAV1FallbackTests {
    /// Plain pictures, then the given error once at `failsAt`.
    private final class StandIn: NativeAV1Hardware, @unchecked Sendable {
        private let lock = NSLock()
        private var pictures = 0, opened = 0
        private var current: CVPixelBuffer?
        private var pending: NativeAV1Refusal?
        let failsAt: Int

        init(failsAt: Int, error: NativeAV1Refusal) { self.failsAt = failsAt; pending = error }

        var count: Int { lock.withLock { pictures } }
        var reopenings: Int { lock.withLock { opened } }

        func decode(_ packet: UnsafeMutablePointer<AVPacket>, into frame: UnsafeMutablePointer<AVFrame>) throws -> Bool {
            try lock.withLock {
                if pictures == failsAt, let error = pending { pending = nil; throw error }
                var made: CVPixelBuffer?
                CVPixelBufferCreate(nil, 1_280, 720, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                                    [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary, &made)
                // A new buffer's bytes are whatever was there before.
                CVPixelBufferLockBaseAddress(made!, [])
                for plane in 0..<2 {
                    memset(CVPixelBufferGetBaseAddressOfPlane(made!, plane)!, 128,
                           CVPixelBufferGetBytesPerRowOfPlane(made!, plane) * CVPixelBufferGetHeightOfPlane(made!, plane))
                }
                CVPixelBufferUnlockBaseAddress(made!, [])
                current = made
                pictures += 1
                frame.pointee.format = AV_PIX_FMT_VIDEOTOOLBOX.rawValue
                frame.pointee.data.3 = Unmanaged.passUnretained(made!).toOpaque().assumingMemoryBound(to: UInt8.self)
                frame.pointee.pts = packet.pointee.pts
                frame.pointee.best_effort_timestamp = packet.pointee.pts
                frame.pointee.duration = packet.pointee.duration
                return true
            }
        }

        func flush() {}
        func reopen() { lock.withLock { opened += 1 } }
    }

    private func play(_ standIn: StandIn, at start: Double = 0, autoplay: Bool, check: (NativeEnginePlayer) async throws -> Void) async throws {
        let player = NativeEnginePlayer(muted: true)
        let view = try ContainerFixtures.mount(player.displayLayer)
        defer { player.close(); view.removeFromSuperview() }
        player.av1Hardware = { _ in standIn }
        await player.open(try await NativeEngineFixtures.input("NativeMediaAV1SDR8Clock.mkv"), at: start, autoplay: autoplay)
        try #require(player.info?.hardwareDecode == true)
        try await check(player)
    }

    /// The clock doesn't jump back, no picture is missing, and the film plays
    /// to its end on dav1d. Hardware stops after 100 pictures (4.167 s), past
    /// the last key packet (4 s): without the refill dav1d would have nothing
    /// to start from and show no picture again, while the clock and the end
    /// look the same. So the refill and its first picture are looked at directly.
    @Test func theFilmGoesOnFromThePictureOnScreen() async throws {
        let standIn = StandIn(failsAt: 100, error: .picture(-12_909))
        try await play(standIn, autoplay: true) { player in
            var refills: [Double] = []
            let flush = player.flushVideo
            player.flushVideo = { renderer, done in
                refills.append(player.currentTime)
                flush(renderer, done)
            }
            defer { player.flushVideo = flush }
            var last = 0.0, largestStep = 0.0, back = 0.0
            let started = ContinuousClock.now
            let finished = await NativeEngineFixtures.wait(20) {
                let now = player.currentTime
                largestStep = max(largestStep, now - last)
                back = max(back, last - now)
                last = now
                return player.state == .ended
            }
            print("AV1_FALLBACK refills=\(refills) first=\(player.firstVisibleTime ?? -1) pictures=\(standIn.count) back=\(back) step=\(largestStep) took=\(ContinuousClock.now - started) \(player.diagnostics)")
            try #require(finished, "\(player.diagnostics)")
            #expect(standIn.count == 100, "hardware isn't asked again in this film")
            #expect(back <= 1.0 / 24 + 0.001, "the position went back \(back) s")
            // Asked for once, at the picture on screen; decoding is ahead of it.
            #expect(refills.count == 1)
            let position = try #require(refills.first)
            #expect(position < 100.0 / 24)
            let first = try #require(player.firstVisibleTime)
            #expect(abs(first - position) <= 1.0 / 24 + 0.001, "dav1d's first picture is at \(first) s, the film was at \(position) s")
        }
    }

    /// Paused at 1 s, decoding runs ahead and stops at picture 30 (the key
    /// packets are at 0 and 2 s). Nobody touches the player: the film's own
    /// picture comes up by itself and the position holds.
    @Test func aPausedFilmGetsItsOwnPictureWithoutTheViewer() async throws {
        let standIn = StandIn(failsAt: 30, error: .picture(-12_909))
        try await play(standIn, at: 1, autoplay: false) { player in
            try #require(await NativeEngineFixtures.wait(10) {
                player.state == .paused && player.videoRenderer.displayedPixelBuffer().map(Self.hasDetail) == true
            }, "\(standIn.count) \(player.diagnostics)")
            #expect(standIn.count == 30)
            #expect(abs(player.currentTime - 1) < 0.001, "\(player.currentTime)")
        }
    }

    /// The system took the session back: hardware is used again after one refill.
    @Test func aLostSessionIsOpenedAgain() async throws {
        let standIn = StandIn(failsAt: 30, error: .picture(-12_903))
        try await play(standIn, autoplay: true) { player in
            try #require(await NativeEngineFixtures.wait(20) { player.state == .ended }, "\(player.diagnostics)")
            #expect(standIn.reopenings == 1)
            #expect(standIn.count > 30, "hardware went on after the refill")
        }
    }

    /// Batch C touches the pipeline and the player every codec passes through.
    /// The new refill has one way in: an AV1 hardware decoder that failed. A
    /// film in another codec never asks for one and never asks for a refill.
    /// Decode only, no renderer: nothing is heard.
    @Test(arguments: ["NativeMediaVP9SDR8Clock.mkv", "NativeMediaMPEG2Clock.mkv", "NativeMediaOpenGOPHEVCClock.mkv"])
    func aFilmInAnotherCodecNeverReachesTheRefill(_ file: String) async throws {
        let input = try await NativeEngineFixtures.input(file)
        let pipeline = NativeEnginePipeline(input: input, hardwareDecodingEnabled: file.contains("VP9")) { _ in
            Issue.record("An AV1 decoder was asked for")
            throw NativeAV1Refusal.notSupported
        }
        defer { pipeline.stop() }
        let opened = try await Task.detached { try pipeline.open() }.value
        #expect(opened.decodesVideo)
        pipeline.start(at: 0)
        var pictures = 0
        let ended = await NativeEngineFixtures.wait(20) {
            while pipeline.video.pop() != nil { pictures += 1 }
            while pipeline.audio.pop() != nil {}
            #expect(!pipeline.takeDecoderRefill())
            return pipeline.video.isDrained
        }
        #expect(ended && pictures > 24, "\(pictures) pictures")
    }

    /// The stand-in's pictures are one flat colour; the fixture's aren't.
    private static func hasDetail(_ image: CVPixelBuffer) -> Bool {
        CVPixelBufferLockBaseAddress(image, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        guard let luma = CVPixelBufferGetBaseAddressOfPlane(image, 0) else { return false }
        let row = CVPixelBufferGetBytesPerRowOfPlane(image, 0) * (CVPixelBufferGetHeight(image) / 2)
        let bytes = (0..<CVPixelBufferGetWidth(image)).map { luma.load(fromByteOffset: row + $0, as: UInt8.self) }
        return Int(bytes.max()!) - Int(bytes.min()!) > 20
    }
}
